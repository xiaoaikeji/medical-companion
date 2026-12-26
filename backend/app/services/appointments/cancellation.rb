module Appointments
  class Cancellation
    class BenefitReview < Marketing::Pending; end

    REASONS = { "time" => "时间不合适", "price" => "价格原因", "staff" => "人员原因",
      "unneeded" => "不再需要", "other" => "其他" }.freeze
    LABELS = REASONS.merge(Change::REASONS, "absent" => "失联且无法继续", "cancel_before_start" => "已核实下单人要求取消",
      "not_started" => "误触开始，核实未履约", "unable" => "协调未能安排").freeze
    PARTIES = { "unknown" => "待核实", "user" => "用户原因", "platform" => "平台原因", "taker" => "服务人员原因" }.freeze
    ACTIONS = { "appointment.cancel_requested" => "提交取消预约", "appointment.cancel_confirmed" => "取消预约成立",
      "appointment.refund_sent" => "登记退款尝试", "appointment.refund_pending" => "退款处理中",
      "appointment.refund_checked" => "退款待核账", "appointment.refund_succeeded" => "确认原路退款",
      "appointment.refund_failed" => "核实退款终止", "appointment.refund_reapplied" => "重新申请退款",
      "appointment.refund_benefits" => "复查退款权益", "appointment.refund_approved" => "核准取消退款", "appointment.refund_reserved" => "复核取消退款额度",
      "appointment.cancel_reviewed" => "核实取消责任", "appointment.manual_refund" => "退款转人工复核" }.freeze

    def self.request!(session, id, version:, reason:, note: nil, coordination: false)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      raise Catalog::Error, "请选择取消原因" unless REASONS.key?(reason)
      note = note.blank? ? nil : Change.note(note)
      result = session.transaction do |buyer|
        scope = Order.appointments.where(id: Directory.id(id), user_id: buyer.id)
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) do |row|
          previous = row.cancellation
          if previous.present?
            unless previous.values_at("initiator_type", "initiator_id", "version", "reason", "note") == [ "user", buyer.id, version, reason, note ]
              raise Catalog::Error, "本单已受理，请查看原进度"
            end
            next row
          end
          raise Catalog::Error, "原安排已变化，请刷新" unless row.lock_version == version
          raise Catalog::Error, "已开始或已结案，请核实中断或售后" if row.fulfillment["started_at"] || row.completed_at
          raise Catalog::Error, "请核实原协调申请" if coordination && !Coordination.open?(row)
          capture!(row, buyer, reason, note)
          audit!(row, buyer, "cancel_requested")
          case row.status
          when "coordinating"
            raise Catalog::Error, "请核实协调状态" unless Coordination.open?(row) && !row.checkout && !row.payment_no
            row.assignment["coordination"] = row.coordination.except("reply_due_at").merge("state" => "cancelled", "updated_at" => stamp)
            row.assign_attributes(status: "cancelled", payment_status: "closed")
            finish!(row)
            Log.record!(source: "user", actor: buyer, target: row, category: "appointment", action: "appointment.cancelled",
              details: { order_no: row.order_no, after: "cancelled", version: row.lock_version })
          when "pending_payment"
            raise Catalog::Error, "请核实原交易" unless row.checkout && row.expires_at && row.payment_status.in?(%w[unpaid paying])
            row.update!(payment: row.payment.merge("closing" => true))
          when "pending_settlement"
            if row.checkout["choice"] == "card"
              row.payment_status = "closed"
              release!(row)
            else
              Settlement.new(row).close!(row.payment)
            end
          when "pending_confirmation", "scheduled"
            cancel_settled!(row)
          else
            raise Catalog::Error, "当前状态不能取消"
          end
          row
        end
      end
      return result unless result.status == "pending_payment"

      # Check the channel after committing closing intent. The same sweep and
      # verified callback finish the request even if the initiating device leaves.
      begin
        PaymentSweep.check!(result.id)
      rescue Payments::Error, WechatPaySettings::Invalid
        # Retain the request, payment and holds. The sweep retries this number.
      end
      result.reload
    end

    def self.capture!(row, actor, reason, note, party: "unknown")
      worker = row.taker_id if row.assignment["status"] == "accepted"
      if row.taker_id
        person = Taker.lock.find(row.taker_id)
        raise Patients::Denied if person.user_id == row.user_id || row.assignment["taker_user_id"] == row.user_id
      end
      row.details["cancellation"] = {
        "initiator_type" => actor.is_a?(User) ? "user" : "admin", "initiator_id" => actor.id,
        "reason" => reason, "note" => note, "requested_at" => stamp, "version" => row.lock_version, "party" => party,
        "basis" => (reason unless party == "unknown"), "taker_id" => worker, "attempt_no" => row.assignment["attempt_no"],
        "taker_user_id" => (row.assignment["taker_user_id"] if worker),
        "exception" => exception?(row, reason)
      }.compact
    end

    def self.exception?(row, reason)
      row.assignment["handoff"] == "review" || row.assignment["exit"].present? ||
        row.details["change"].present? || row.assignment["review_reason"].present? || reason == "staff"
    end

    def self.cancel_settled!(row)
      raise Catalog::Error, "请核实原单结清依据" unless row.payment_status.in?(%w[covered paid]) && row.cancellation.present?
      Settlement.new(row).verify_settled!(releasing: true)
      release!(row)
    end

    def self.release!(row)
      row.cancellation["exception"] ||= exception?(row, row.cancellation["reason"])
      Fulfillment.archive!(row)
      data = row.details
      data.except!("verification", "checkin_authorization", "verification_code")
      data["arrangement_revision"] = data.fetch("arrangement_revision", 0) + 1
      data["materials"]&.merge!("authorized_documents" => [], "revisions" => {}, "assignment" => nil)
      data["assignment"] = row.assignment.except("accepted_scope", "handoff", "exit", "direct_pending", "deadline",
        "verification", "checkin_authorization", "verification_code").merge("status" => "cancelled")
      data["assignment"]["hold"]&.merge!("status" => "released")
      data["change"] = data["change"].except("due").merge("state" => "cancelled") if data["change"]
      row.assign_attributes(status: "cancelled", taker: nil)
      Redemption.cancel!(row, row.cancellation.fetch("reason")) { row.save! }
      finish!(row)
    end

    def self.finish!(row)
      return unless row.cancellation.present? && !row.cancellation["closed_at"]
      raise Catalog::Error, "请复核未履约结果" unless row.status == "cancelled" && !row.supplement? &&
        (!row.fulfillment["started_at"] || row.fulfillment.dig("termination", "result") == "not_started")
      row.cancellation["closed_at"] = stamp
      row.cancellation["notice"] = "pending" if row.cancellation["taker_id"]
      registration = CancellationRefund.new(row).register! if row.paid.positive? && !row.cancellation_request
      restore!(row)
      row.save!
      log = audit!(row, nil, "cancel_confirmed", refund_no: registration&.fetch("refund_no"))
      InvitationNotice.enqueue(log) if row.cancellation["taker_id"]
    end

    def self.review!(admin, id, version:, party:, note:)
      raise Catalog::Error, "请核实本单责任" unless PARTIES.except("unknown").key?(party)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        row = scope.appointments.where(id: Directory.id(id))
        raise ActiveRecord::RecordNotFound unless row.exists?
        PaymentReceiver.locked(row) do |order|
          facts = order.cancellation
          unless order.lock_version == version && order.status == "cancelled" && facts["closed_at"] && facts["party"] == "unknown"
            raise Catalog::Error, "请刷新原单核实办理进度"
          end
          facts.merge!("party" => party, "reviewer_id" => actor.id, "reviewed_at" => stamp, "basis" => Change.note(note))
          restore!(order)
          order.save!
          audit!(order, actor, "cancel_reviewed")
        end
      end
    end

    def self.restore!(row)
      pending = row.details["unfulfilled"]
      return unless row.payment_status == "covered" && pending&.fetch("benefits_pending", false)
      party = row.cancellation.fetch("party").to_sym
      begin
        Order.transaction(requires_new: true) do
          Marketing::Checkout.refund!(user: row.user, number: row.order_no, refund: "undo.#{row.order_no}",
            outcome: "success", cents: 0, responsibility: party)
        end
        pending["benefits_pending"] = false
        row.cancellation["benefits_returned_at"] = stamp
      rescue Points::Pending, BenefitReview
        raise unless party.in?(%i[unknown taker])
      end
    end

    def self.audit!(row, actor, event, refund_no: nil)
      facts = row.cancellation
      source = actor ? (actor.is_a?(User) ? "user" : "admin") : "system"
      details = facts.slice("reason", "party", "route", "attempt_no", "taker_id").merge("order_no" => row.order_no,
        "result" => row.status, "version" => row.lock_version)
      details["refund_no"] = refund_no if refund_no
      log = Log.record!(source: source, actor: actor, target: row, category: "appointment", action: "appointment.#{event}", details: details)
      AppointmentRefundNoticeWorker.enqueue_after_commit(log) if refund_no
      log
    end

    def self.stamp = Time.current.iso8601(6)

    private_class_method :release!, :restore!, :stamp
  end
end
