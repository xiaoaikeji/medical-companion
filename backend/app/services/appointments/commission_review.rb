module Appointments
  class CommissionReview
    DECISIONS = { "retain" => "保留原额", "adjust" => "调整应得", "void" => "作废", "pause" => "继续暂停" }.freeze

    def self.call(admin, id, row_id:, version:, row_version:, decision:, amount:, reason:, checked:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        parent = scope.appointments.lock.find(id)
        row = row_id == parent.id ? parent : scope.for_parents(parent.id).lock.find_by!(id: row_id, user_id: parent.user_id, app_id: parent.app_id)
        entry = row.details["commission"]
        raise Patients::Denied unless row.status == "completed" && entry && parent.status == "completed"
        unless parent.lock_version == version && row.lock_version == row_version &&
            entry["status"].in?(%w[paused pending]) && !Fund.exists?(kind: Fund::COMMISSION, order_id: row.id)
          raise Catalog::Error, "本笔佣金已变化，请按最新记录重新核对"
        end
        raise Catalog::Error, "请逐项核实履约及责任" unless checked == "1" && DECISIONS.key?(decision)
        check = CommissionCheck.new(parent, row)
        check.verify_payment! if check.clear?
        if check.clear? && !User.exists?(id: row.details["commission_payee_id"])
          raise Catalog::Error, "原收款账号待核实"
        end
        if decision != "pause" && !check.clear?
          raise Catalog::Error, (check.blocks + check.problems).uniq.join("、")
        end
        before = entry["cents"]
        raise Catalog::Error, "请先核实原应得金额" unless before.is_a?(Integer) && before >= 0
        after = retained(decision, amount, before)
        if decision == "retain" && after.zero?
          raise Catalog::Error, "本单应得为零，请核实是否作废"
        end
        history = row.details["commission_adjustments"] ||= []
        item = { "decision" => decision, "before_cents" => before, "amount_cents" => after, "reviewer_id" => actor.id,
          "at" => Time.current.iso8601(6), "refunded" => row.refunded, "sequence" => history.size + 1,
          "cases" => CommissionCheck.case_revision(row) }
        item["reason"] = RefundReview.note_cipher.encrypt_and_sign(Change.note(reason), purpose: purpose(row, item))
        history << item
        status = { "pause" => "paused", "void" => "void" }.fetch(decision, "pending")
        entry.merge!("status" => status, "cents" => after)
        row.details.delete("commission_issue") unless decision == "pause"
        row.save!
        CommissionSettlement.audit!(parent, row, "review", actor: actor, decision: decision, before_cents: before, amount_cents: after)
      end
    end

    def self.reason(row, item)
      RefundReview.note_cipher.decrypt_and_verify(item.fetch("reason"), purpose: purpose(row, item))
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, KeyError, TypeError
      nil
    end

    def self.purpose(row, item)
      [ "commission", row.id, row.details["commission_payee_id"], *item.values_at("sequence", "reviewer_id", "decision",
        "at", "refunded", "cases", "before_cents", "amount_cents") ].to_json
    end

    def self.retained(decision, amount, before)
      if decision == "adjust"
        if amount.is_a?(String) && amount.match?(/\A\d{1,12}(?:\.\d{1,2})?\z/)
          cents = (BigDecimal(amount) * 100).to_i
          return cents if cents.positive? && cents < before
        end
        raise Catalog::Error, "请填低于原应得的正数，最多两位小数。金额为零请选择作废"
      end
      raise Catalog::Error, "只有调整应得需要填写金额" if amount.present?
      decision == "void" ? 0 : before
    end
    private_class_method :retained, :purpose
  end
end
