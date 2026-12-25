module PassSales
  class Request
    # Independent complaint, compensation and risk evidence. Absence never
    # qualifies a request for unattended processing.
    class_attribute :evidence_reader, instance_accessor: false

    def self.preview(session, id, action:, counts: {}, requested_cents: nil)
      owned(session, id) do |row, _|
        input = { "action" => action, "counts" => counts, "requested_cents" => requested_cents }
        facts = Plan.new(row).quote(action, counts, requested_cents)
        payload = [ row.lock_version, input, Appointments::Checkout.fingerprint(facts.to_json) ]
        facts["card"].delete("holder")
        facts.slice("card", "cash").merge("ticket" => verifier.generate(payload, purpose: purpose(row)))
      end
    end

    def self.request!(session, id, ticket:, reason:)
      owned(session, id) do |row, identity|
        data = verifier.verified(ticket, purpose: purpose(row)) if ticket.is_a?(String)
        raise Catalog::Error, "请核对原卡与退款申请" unless data
        version, input, digest = data
        text = Appointments::Change.note(reason)
        if (prior = row.refund_items.find { |item| item["version"] == version })
          raise Catalog::Error, "该次申请已登记" unless prior["input"] == input && note(row, prior) == text
          next public_result(prior)
        end
        facts = Plan.new(row).quote(*input.values_at("action", "counts", "requested_cents"))
        unless version == row.lock_version && digest == Appointments::Checkout.fingerprint(facts.to_json)
          raise Catalog::Error, "可退金额或次数已变化，请重新确认"
        end
        zero = row.paid.zero?
        number = zero ? "benefit.#{SecureRandom.hex(12)}" : Appointments::RefundBalance.new(row).number!
        cash = facts["cash"]
        item = { "kind" => zero ? "pass_benefit" : "pass", "version" => version, "refund_no" => number,
          "payment_no" => row.payment_no, "transaction_no" => row.payment["transaction_no"], "status" => "requested",
          "decision" => "manual", "applicant_id" => row.user_id, "identity_id" => identity.id, "input" => input,
          "requested_at" => Time.current.iso8601(6), "suggestion" => { "basis" => facts } }
        item["reason"] = seal(row, item, text)
        unless zero
          item.merge!(cash.slice("requested_cents", "suggested_cents"))
          item["amount_cents"] = [ cash["ceiling_cents"], cash["requested_cents"] ].compact.min
          row.refund_status = "processing"
        end
        Plan.lock_shares!(row, item, facts["card"])
        (row.refund["items"] ||= []) << item
        save!(row, item, identity.user, "requested")
        item = row.refund_items.last
        Review.automatic!(row, item) if !zero && automatic_evidence(row, item, facts)
        public_result(item)
      end
    end

    def self.reapplicable?(row, prior)
      prior["kind"] == "pass" && prior["status"] == "failed" && prior["attempted"] && !prior["issue"] &&
        prior["verified_at"] && prior["channel_state"] == "CLOSED" && prior["channel_refund_no"] &&
        prior["payer_refund_cents"].to_i.zero? && !prior["refunded_at"] && row.pending_refunds.empty? &&
        row.refund_items.none? { |r| r["previous_refund_no"] == prior["refund_no"] }
    end

    def self.reapply!(row, prior, actor, explanation)
      raise Catalog::Error, "请核实原退款终止结果" unless reapplicable?(row, prior)
      input = prior.fetch("input")
      basis = Plan.new(row).quote(*input.values_at("action", "counts", "requested_cents"))
      item = prior.slice("kind", "applicant_id", "identity_id", "payment_no", "transaction_no", "input", "requested_cents")
      item.merge!("previous_refund_no" => prior["refund_no"], "refund_no" => Appointments::RefundBalance.new(row).number!,
        "decision" => "manual", "requested_at" => Time.current.iso8601(6), "version" => row.lock_version,
        "status" => "requested", "suggestion" => { "basis" => basis }, "suggested_cents" => basis.dig("cash", "suggested_cents"),
        "amount_cents" => [ item["requested_cents"], basis.dig("cash", "ceiling_cents") ].compact.min, "reopened_by" => actor.id)
      item["reason"] = seal(row, item, note(row, prior))
      item["reapply_note"] = seal(row, item, explanation, "reapply_note")
      Plan.lock_shares!(row, item, basis.fetch("card"))
      row.refund_items << item
      row.refund_status = "processing"
      save!(row, item, actor, "reapply")
      item
    end

    def self.automatic_evidence(row, item, basis)
      card = basis["card"]
      return unless row.paid.positive? && row.refund_items.one? && row.refunded.zero? && card["whole"] &&
        card["holder"] == row.user_id && !card["occupied"] && !card["used"] && !card["expired"] &&
        item["input"]["action"] == "void" && item["requested_cents"].in?([ nil, row.paid ]) &&
        item["amount_cents"] == row.paid && !row.pass_card.marketing_events.exists?(action: "receive")
      facts = evidence_reader&.call(row)
      return unless facts.is_a?(Hash) && facts[:payment_no] == row.payment_no && facts[:purchase_id] == row.id &&
        facts[:reference].present? && facts[:party] == "user" &&
        %i[no_dispute no_complaint no_compensation no_anomaly].all? { |key| facts[key] == true }
      Appointments::Checkout.fingerprint(facts[:reference].to_s)
    end

    def self.owned(session, id)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |user, identity|
        scope = PassPurchase.where(id: Directory.id(id), user: user)
        raise Patients::Denied unless scope.exists?
        Payment.locked(scope) { |row| yield row, identity }
      end
    end

    def self.history(session, id)
      owned(session, id) { |row, _| row.refund_items.reverse.map { |item| public_result(item) } }
    end

    def self.public_result(item)
      item.slice("kind", "refund_no", "status", "requested_at", "reviewed_at", "amount_cents", "requested_cents",
        "payer_refund_cents", "card_action", "revoked_benefits").deep_dup
    end

    def self.save!(row, item, actor, event)
      row.save!
      source = actor.is_a?(Admin) ? "admin" : (actor ? "user" : "system")
      Log.record!(source: source, actor: actor, category: "plan", action: "plan.refund", target: row.user,
        details: { operation: event, number: row.number, record_id: row.pass_card.id, refund_no: item["refund_no"],
          card_action: item["card_action"], step: item["status"], cents: item["amount_cents"],
          issue: item["issue"], units: item["revoked_benefits"].sum { |v| v["count"] } }.compact)
    end

    def self.note(row, item, field = "reason")
      Appointments::RefundReview.note_cipher.decrypt_and_verify(item[field], purpose: purpose(row, item, field)) if item[field]
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      nil
    end

    def self.seal(row, item, text, field = "reason")
      Appointments::RefundReview.note_cipher.encrypt_and_sign(text, purpose: purpose(row, item, field))
    end

    def self.purpose(row, item = {}, field = nil) = [ "pass", row.id, row.user_id, item["refund_no"], field ].to_json
    def self.verifier = Rails.application.message_verifier("pass-purchase-request")
    private_class_method :owned, :verifier
  end
end
