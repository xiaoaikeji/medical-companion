module Api
  module MiniProgram
    class MembershipPurchasesController < BaseController
      include AccountPagination
      wrap_parameters false

      STATES = %w[created paying active closed ended reconcile].freeze

      class InvalidPurchase < StandardError; end

      def index
        return head :not_found unless Memberships.policy == PeizhenMemberships

        scope = MembershipRecord.fees.select(:id, :number, :state, :cents, :paid, :refunded, :refund_status, :data, :payment, :created_at)
        render_account_page(scope, "会员购买记录") { |page| page.map { |row| serialize(row) } }
      rescue InvalidPurchase
        render_error(:conflict, "membership_purchase_unavailable", "会员购买记录异常，请稍后重试")
      end

      private

      def valid_refund?(status, paid, refunded)
        case status
        when "none" then refunded.zero?
        when "processing" then paid && refunded < paid
        when "partial" then refunded.positive? && refunded < paid
        when "full" then refunded.positive? && refunded == paid
        end
      end

      def serialize(row)
        data = row.data
        payment = row.payment
        raise InvalidPurchase unless row.id.is_a?(Integer) && row.id.positive? && row.id <= MAX_SAFE_INTEGER
        raise InvalidPurchase unless data.is_a?(Hash)
        raise InvalidPurchase unless payment.is_a?(Hash)

        number = row.number
        title = data["title"]
        raw_state = row.state
        price = data["price"]
        credit = data["credit"]
        due = row.cents
        paid = row.paid
        refunded = row.refunded
        refund_status = row.refund_status
        created_at = row.created_at&.utc&.iso8601(3)

        raise InvalidPurchase unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)
        raise InvalidPurchase unless title.is_a?(String) && title.present?
        raise InvalidPurchase unless STATES.include?(raw_state)
        raise InvalidPurchase unless price.is_a?(Integer) && price.positive? && price <= MAX_SAFE_INTEGER
        raise InvalidPurchase unless credit.is_a?(Integer) && credit >= 0 && credit <= MAX_SAFE_INTEGER
        raise InvalidPurchase unless due.is_a?(Integer) && due >= 0 && due <= MAX_SAFE_INTEGER
        raise InvalidPurchase unless price - credit == due
        raise InvalidPurchase unless paid.nil? || (paid.is_a?(Integer) && paid >= 0 && paid <= MAX_SAFE_INTEGER)
        raise InvalidPurchase unless refunded.is_a?(Integer) && refunded >= 0 && refunded <= (paid || 0)
        raise InvalidPurchase unless paid.nil? || paid == due
        raise InvalidPurchase unless valid_refund?(refund_status, paid, refunded)
        raise InvalidPurchase unless created_at

        state = payment["issue"].present? ? "reconcile" : raw_state

        {
          id: row.id,
          number: number,
          title: title,
          state: state,
          price: price,
          credit: credit,
          due: due,
          paid: paid,
          refunded: refunded,
          refund_status: refund_status,
          created_at: created_at
        }
      end
    end
  end
end
