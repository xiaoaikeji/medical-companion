module Api
  module MiniProgram
    class PassPurchasesController < BaseController
      include AccountPagination
      wrap_parameters false

      NUMBER_PATTERN = /\A[A-Za-z0-9._-]{1,96}\z/

      class InvalidPurchase < StandardError; end

      def index
        return head :not_found unless Marketing.plans == PeizhenMarketing

        scope = PassPurchase.where.not(app_id: nil)
          .select(:id, :number, :state, :paid, :refunded, :refund_status, :snapshot, :payment, :payment_no, :refund, :created_at)
        render_account_page(scope, "购卡记录") do |page|
          totals = legacy_refunds(page)
          now = Time.current
          page.map { |row| serialize(row, totals, now) }
        end
      rescue InvalidPurchase
        render_error(:conflict, "pass_purchase_unavailable", "购卡记录异常，请稍后重试")
      end

      private

      # Standalone Marketing::Passes refunds only recorded the held and confirmed shares.
      # Never add these entries to a PassSales receipt for the same card.
      def legacy_refunds(page)
        ids = page.select { |row| row.payment_no.nil? && row.refund == {} && row.paid&.positive? }.map(&:id)
        return {} if ids.empty?

        PassEntry.joins(:pass_card).where(pass_cards: { pass_purchase_id: ids }, kind: "refund", state: %w[held confirmed])
          .group("pass_cards.pass_purchase_id", :state).sum(:cents)
      end

      def refund_summary(row, totals)
        held = totals.fetch([ row.id, "held" ], 0)
        confirmed = totals.fetch([ row.id, "confirmed" ], 0)
        return [ row.refund_status, row.refunded ] if held.zero? && confirmed.zero?
        raise InvalidPurchase unless row.refund_status == "none" && row.refunded.zero? && held + confirmed <= row.paid

        [ held.positive? ? "processing" : (confirmed == row.paid ? "full" : "partial"), confirmed ]
      end

      def valid_state?(state, due, paid, status)
        case state
        when "reserved", "closed" then paid.nil?
        when "paid" then paid == due && status != "full"
        when "retired" then paid == due
        when "refunded" then paid == due && status == "full"
        end
      end

      def valid_refund?(status, paid, refunded)
        case status
        when "none" then refunded.zero?
        when "processing" then paid && refunded < paid
        when "partial" then paid && refunded.positive? && refunded < paid
        when "full" then refunded.positive? && refunded == paid
        end
      end

      def pending_check?(row, now)
        payment = row.payment
        return true if payment["issue"].present?
        return false unless row.state == "reserved" && payment["prepay_attempted"] && payment["prepay_outcome"] != "rejected"
        return true if payment["closing"] || payment["prepay_outcome"] == "unknown"

        deadline = row.snapshot["payment_deadline"]
        !deadline.is_a?(String) || Time.iso8601(deadline) <= now
      rescue ArgumentError
        raise InvalidPurchase
      end

      def serialize(row, totals, now)
        raise InvalidPurchase unless row.snapshot.is_a?(Hash) && row.payment.is_a?(Hash) && row.refund.is_a?(Hash)
        raise InvalidPurchase unless row.id.between?(1, MAX_SAFE_INTEGER) && NUMBER_PATTERN.match?(row.number)

        name = row.snapshot["name"]
        due = row.snapshot["due"]
        paid = row.paid
        status, refunded = refund_summary(row, totals)
        raise InvalidPurchase unless name.is_a?(String) && name.present?
        raise InvalidPurchase unless due.is_a?(Integer) && due.between?(0, MAX_SAFE_INTEGER)
        raise InvalidPurchase unless valid_state?(row.state, due, paid, status) && valid_refund?(status, paid, refunded)

        {
          id: row.id, number: row.number, name: name, state: pending_check?(row, now) ? "reconcile" : row.state,
          due: due, paid: paid, refunded: refunded, refund_status: status, created_at: row.created_at.utc.iso8601(3)
        }
      end
    end
  end
end
