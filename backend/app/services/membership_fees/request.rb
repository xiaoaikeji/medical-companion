module MembershipFees
  class Request
    def self.preview(session, id, intent:, requested_cents: nil)
      Account.owner(session) do |account, identity|
        row = account.purchase!(id)
        basis = Plan.new(row, account).calculate(intent, requested_cents, intake: true)
        input = [ intent, requested_cents, digest([ basis, row.refund_items ]) ]
        basis.slice("cash", "intent", "after", "after_credit", "blocked").merge(
          "ticket" => verifier.generate(input, purpose: purpose(row, {}, identity.id)))
      end
    end

    def self.request!(session, id, ticket:, reason:)
      Account.owner(session) do |account, identity|
        row = account.purchase!(id)
        data = verifier.verified(ticket, purpose: purpose(row, {}, identity.id)) if ticket.is_a?(String)
        raise Patients::Denied unless data
        intent, requested, key = data
        text = Appointments::Change.note(reason)
        if (prior = row.refund_items.find { |item| item["key"] == key })
          raise Catalog::Error, "申请已登记，请核对记录" unless note(row, prior) == text
          next public_result(prior)
        end
        basis = Plan.new(row, account).calculate(intent, requested, intake: true)
        raise Catalog::Error, "金额或资格已变化，请重新确认" unless digest([ basis, row.refund_items ]) == key
        item = { "identity_id" => identity.id, "applicant_id" => identity.user_id, "intent" => intent, "key" => key }
        register!(account, row, item, basis, text)
        public_result(item)
      end
    end

    def self.history(session, id)
      Account.owner(session) { |account| account.purchase!(id).refund_items.reverse.map { |r| public_result(r) } }
    end

    def self.public_result(item)
      item.slice("kind", "refund_no", "intent", "status", "requested_at", "requested_cents", "amount_cents",
        "reviewed_at", "payer_refund_cents", "effect").deep_dup
    end

    def self.register!(account, row, item, basis, reason, explanation = nil)
      zero = row.paid.zero?
      no = zero ? Purchase.business_number!(Time.current) : Appointments::RefundBalance.new(row).number!
      item.merge!("kind" => zero ? "fee_exit" : "fee", "refund_no" => no, "payment_no" => row.payment_no,
        "transaction_no" => row.payment["transaction_no"], "status" => "requested", "decision" => "manual",
        "requested_at" => Time.current.iso8601(6), "suggestion" => { "basis" => basis })
      item["reason"] = seal(row, item, reason)
      item["reapply_note"] = seal(row, item, explanation, "reapply_note") if explanation
      unless zero
        item.merge!(basis.fetch("cash").slice("requested_cents", "suggested_cents"))
        item["amount_cents"] = basis.fetch("amount")
        account.records.create!(kind: "refund", parent: row, number: no, state: "pending", cents: item["amount_cents"],
          data: { "intent" => item["intent"] })
        row.refund_status = "processing"
      end
      (row.refund["items"] ||= []) << item
      account.record_fee!("request", item)
      save!(row, item, "requested", account.actor || account.user)
      item
    end
    private_class_method :register!

    def self.reapply!(account, row, prior, explanation)
      raise Catalog::Error, "请核实原退款终止结果" unless reapplicable?(row, prior)
      item = prior.slice("applicant_id", "identity_id", "intent").merge("previous_refund_no" => prior["refund_no"])
      basis = Plan.new(row, account).calculate(item["intent"], prior["requested_cents"], intake: true)
      register!(account, row, item, basis, note(row, prior), explanation)
    end

    def self.reapplicable?(row, prior)
      prior["kind"] == "fee" && prior["status"] == "failed" && prior["attempted"] && !prior["issue"] &&
        prior["verified_at"] && prior["channel_state"] == "CLOSED" && prior["channel_refund_no"] &&
        prior["payer_refund_cents"].to_i.zero? && !prior["refunded_at"] && row.pending_refunds.empty? &&
        row.refund_items.none? { |r| r["previous_refund_no"] == prior["refund_no"] }
    end

    def self.save!(row, item, event, actor = nil)
      row.save!
      source = actor.is_a?(Admin) ? "admin" : (actor ? "user" : "system")
      Log.record!(source: source, actor: actor, category: "membership", action: "membership.fee", target: row.user,
        details: { operation: event, number: row.number, record_id: row.id, refund_no: item["refund_no"],
          step: item["status"], cents: item["amount_cents"], issue: item["issue"] }.compact)
    end

    def self.digest(data) = Appointments::Checkout.fingerprint(data.to_json)
    def self.note(row, item, field = "reason")
      Appointments::RefundReview.note_cipher.decrypt_and_verify(item[field], purpose: purpose(row, item, field)) if item[field]
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      nil
    end

    def self.seal(row, item, text, field = "reason")
      Appointments::RefundReview.note_cipher.encrypt_and_sign(text, purpose: purpose(row, item, field))
    end

    def self.purpose(row, item, field) = [ "fee", row.id, row.user_id, item["refund_no"], field ].to_json
    def self.verifier = Rails.application.message_verifier("membership-fee-refund")
    private_class_method :verifier
  end
end
