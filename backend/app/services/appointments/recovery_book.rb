module Appointments
  # Reconstruct the order's outstanding amounts from signed decisions and
  # the original, append-only funds. No cached paid or pending totals.
  class RecoveryBook
    attr_reader :row, :events, :receipt, :changes, :approved, :net, :proposal, :lots

    def self.for_orders(rows)
      history = Fund.where(order_id: rows.map(&:id), kind: [ Fund::COMMISSION, Fund::RECOVERY, Fund::CORRECTION ])
        .order(:id).group_by(&:order_id)
      rows.to_h { |row| [ row.id, read(row, history.fetch(row.id, [])) ] }
    end

    def self.read(row, history = nil)
      new(row, history)
    rescue Catalog::Error
      nil
    end

    def initialize(row, history = nil)
      @row = row
      @events = row.details.fetch("recovery_events", [])
      @changes = history || Fund.where(order_id: row.id, kind: [ Fund::COMMISSION, Fund::RECOVERY, Fund::CORRECTION ]).order(:id).to_a
      @receipt = @changes.shift
      check!(receipt && receipt.kind == Fund::COMMISSION && row.status == "completed" &&
        row.details.dig("commission", "status").in?(%w[paid settled]) && receipt.user_id == row.details["commission_payee_id"] &&
        receipt.amount == row.details.dig("commission", "cents") && receipt.amount.positive? && receipt.frozen_change.zero?)
      @approved = @net = 0
      @lots, @decisions, @reversed, @debits = {}, {}, {}, {}
      events.each_with_index { |event, i| apply(event, i + 1) }
      changes.each { |entry| reconcile(entry) }
      check!(@reversed.empty? && row.details.fetch("recovery_approved_cents", 0) == approved &&
        net.between?(0, approved) && approved <= receipt.amount && lots.values.sum { |lot| lot[:left] } == pending)
    rescue KeyError, TypeError, NoMethodError, ArgumentError
      raise Catalog::Error, "本笔佣金和追回明细不符，请先核账"
    end

    def pending = approved - net
    def correctable(fund) = @debits.fetch(fund.id)
    def handled?(source) = @decisions.key?(source["event_id"])

    def available
      RecoveryEvidence.new(row).available.reject { |source| handled?(source) }
    end

    def self.purpose(row, event)
      [ "commission-recovery", row.id, row.details["commission_payee_id"], event.except("note").sort ].to_json
    end

    def self.note(row, event)
      RefundReview.note_cipher.decrypt_and_verify(event.fetch("note"), purpose: purpose(row, event))
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, KeyError, TypeError
      nil
    end

    private

    def check!(condition)
      raise Catalog::Error, "本笔佣金和追回明细不符，请先核账" unless condition
    end

    def apply(event, sequence)
      check!(event["sequence"] == sequence && event["receipt_id"] == receipt.id && self.class.note(row, event).present?)
      case event.fetch("action")
      when "proposed"
        check!(!proposal && !handled?(event) && event.fetch("retain").between?(0, receipt.amount - approved - 1))
        @proposal = event
      when "approved", "rejected"
        check!(proposal && proposal["sequence"] == event["proposal"])
        if event["action"] == "approved"
          delta = receipt.amount - proposal.fetch("retain") - approved
          check!(delta.positive? && event["amount"] == delta)
          @approved += delta
          @decisions[proposal["event_id"]] = sequence
          @lots[sequence.to_s] = { left: delta, source: proposal }
        end
        @proposal = nil
      when "corrected"
        amount = event.fetch("amount")
        id = event.fetch("fund_id")
        check!(amount.positive? && !@reversed.key?(id))
        @reversed[id] = event
        @approved -= amount
      else
        check!(false)
      end
      check!(approved.between?(0, receipt.amount) && event["approved"] == approved)
    end

    def reconcile(fund)
      check!(fund.user_id == receipt.user_id && fund.frozen_change.zero?)
      if fund.kind == Fund::RECOVERY
        check!(fund.amount.negative? && fund.recovery_parts.values.sum == -fund.amount)
        fund.recovery_parts.each do |key, cents|
          lot = @lots.fetch(key)
          check!(cents.positive? && cents <= lot[:left])
          lot[:left] -= cents
        end
        @debits[fund.id] = -fund.amount
      else
        correction = @reversed.delete(fund.id)
        check!(correction && correction["debit_id"] == fund.original_fund_id && correction["amount"] == fund.amount &&
          @debits.fetch(fund.original_fund_id) >= fund.amount &&
          fund.idempotency_key == "correction:#{fund.original_fund_id}:#{correction['number']}")
        @debits[fund.original_fund_id] -= fund.amount
      end
      @net -= fund.amount
      check!(net.between?(0, receipt.amount))
    end
  end
end
