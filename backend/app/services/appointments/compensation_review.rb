module Appointments
  class CompensationReview
    def self.call(admin, id, version:, decision:, amount:, reason:, checked:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        rows = scope.appointments.where(id: Directory.id(id), status: "cancelled")
        hint = rows.take!
        payee = hint.cancellation["taker_user_id"]
        accounts = Income.lock_accounts(hint.user_id, payee, order_ids: [ hint.id ])
        row = rows.lock.take!
        claim = row.compensation
        raise Patients::Denied unless claim && payee == claim["user_id"] && payee == row.cancellation["taker_user_id"] &&
          accounts.key?(payee) && claim["taker_id"] == row.cancellation["taker_id"] && claim["attempt_no"] == row.cancellation["attempt_no"]
        raise Catalog::Error, "本单已变化，请重新核对" unless row.lock_version == version && claim["status"] == "pending" &&
          !Fund.exists?(order_id: row.id, user_id: payee, kind: Fund::COMPENSATION)
        raise Catalog::Error, "请核实取消、承接人和行程凭证" unless checked == "1" && decision.in?(%w[approved rejected])
        CompensationCase.new(row).verify!(Time.iso8601(claim.fetch("departed_at")))
        unless Compensation.text(row, "journey").present? && Compensation.text(row, "application_reason").present? &&
            claim["attachment_ids"].present? && Time.iso8601(claim.fetch("requested_at")).between?(Time.iso8601(row.cancellation.fetch("closed_at")), Time.current)
          raise Catalog::Error, "请核对原申请和行程依据"
        end
        note = Change.note(reason)
        if decision == "approved"
          claim["attachment_ids"].each { |photo| CompensationPhoto.read(row, photo) }
          claim["amount_cents"] = cents(amount)
        elsif amount.present?
          raise Catalog::Error, "驳回无需填写金额"
        end
        claim.merge!("status" => decision, "reviewer_id" => actor.id, "reviewed_at" => Time.current.iso8601(6))
        claim["reason"] = Compensation.seal(row, claim, "reason", note)
        claim["fund_id"] = Income.new(row, accounts.fetch(payee)).compensation!.id if decision == "approved"
        row.save!
        Compensation.audit!(row, actor, decision)
        decision
      end
    rescue MediaUpload::Invalid, ActiveStorage::FileNotFoundError, ArgumentError, KeyError
      raise Catalog::Error, "请核实原申请、出发时间和凭证"
    end

    # Preserve an immutable automatic plan if compensation was requested
    # after its approval but before dispatch. Confirm the full refund
    # independently, without waiting for the compensation decision.
    def self.confirm_refund!(admin, id, version:, checked:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        rows = scope.appointments.where(id: Directory.id(id))
        raise ActiveRecord::RecordNotFound unless rows.exists?
        PaymentReceiver.locked(rows) do |row|
          unless row.lock_version == version && refund_pending?(row) && checked == "1"
            raise Catalog::Error, "请核实原单未履约和待全退金额"
          end
          CompensationCase.new(row).verify!
          request = row.cancellation_request
          record = { "reviewer_id" => actor.id, "at" => Time.current.iso8601(6),
            "refund_no" => request["refund_no"], "requested_at" => row.compensation["requested_at"] }
          record["proof"] = refund_verifier.generate(refund_basis(row, record))
          row.cancellation["full_refund_check"] = record
          row.save!
          RefundReview.verify_approval!(row)
          Compensation.audit!(row, actor, "refund")
        end
      end
    end

    def self.refund_pending?(row)
      request = row.cancellation_request
      row.compensation && request && request["status"] == "approved" && request["decision"] == "auto_service" &&
        !request["attempted"] && !refund_confirmed?(row)
    end

    # The shared desk only displays a case. Actual confirmation and
    # execution still use the locked, authoritative check below.
    def self.confirmation_visible?(row)
      actor = signed_reviewer(row)
      return false unless actor && Setting.exists?(key: "admin_user_access:#{actor.id}")

      access = Admins::UserAccess.new(actor)
      access.coordinate_orders? && access.orders.exists?(row.id)
    end

    def self.refund_confirmed?(row)
      actor = signed_reviewer(row)
      return false unless actor

      Admins::UserAccess.with_order_handler(actor) { |scope, _| scope.exists?(row.id) }
    rescue Patients::Denied, ActiveRecord::RecordNotFound
      false
    end

    def self.signed_reviewer(row)
      record = row.cancellation["full_refund_check"]
      return unless record.is_a?(Hash) && row.compensation && row.cancellation_request && record["proof"].is_a?(String) &&
        record["requested_at"] == row.compensation["requested_at"] && record["refund_no"] == row.cancellation_request["refund_no"] &&
        refund_verifier.verified(record["proof"]) == refund_basis(row, record)
      Admin.find_by(id: record["reviewer_id"])
    end
    private_class_method :signed_reviewer

    def self.refund_verifier = Rails.application.message_verifier("appointment-compensation-full-refund")

    def self.refund_basis(row, record)
      [ CompensationPhoto.scope(row), row.payment_no, row.cancellation_request["amount_cents"],
        *record.values_at("refund_no", "requested_at", "reviewer_id", "at") ]
    end
    private_class_method :refund_basis, :refund_verifier

    def self.cents(amount)
      if amount.is_a?(String) && amount.match?(/\A\d{1,12}(?:\.\d{1,2})?\z/)
        value = (BigDecimal(amount) * 100).to_i
        return value if value.positive?
      end
      raise Catalog::Error, "核准金额须大于零，最多两位小数"
    end
    private_class_method :cents
  end
end
