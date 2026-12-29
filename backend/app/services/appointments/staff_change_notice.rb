module Appointments
  # A confirmed change can retain the accepted worker or release that
  # worker. The replacement's invitation is a separate dispatch event.
  class StaffChangeNotice
    RESCHEDULED = "appointment.staff_rescheduled"
    RELEASED = "appointment.staff_released"
    TIPS = { RESCHEDULED => "预约安排有更新，请核对最新办理进度", RELEASED => "原服务安排已解除" }.freeze

    def self.key(order, event, owner)
      return unless event.action == "appointment.change_applied" && event.category == "appointment" &&
        event.target_type == "Order" && event.target_id == order.id && event.status == "success" &&
        event.source == "user" && event.actor_type == "User" && event.actor_id == order.user_id &&
        owner.is_a?(Integer) && owner != order.user_id && Change.before_start?(order) && order.scheduled_at.future?

      last = order.details.fetch("arrangement_history", []).last
      plan = order.details["change"]
      return unless last.is_a?(Hash) && plan.is_a?(Hash) && last["action"] == "change_applied" &&
        last["prior_worker"] == owner && last["change"] == plan && last["actor"] == "User" && last["actor_id"] == order.user_id &&
        plan["state"] == "applied" && plan["prior_status"] == "accepted" && plan["current_id"] == plan["from_id"] &&
        plan["at"] == order.scheduled_at.iso8601 && plan["taker_id"] == order.taker_id &&
        plan["user_id"] == order.assignment["taker_user_id"] && plan["round"].is_a?(String) && BusinessNumber::FORMAT.match?(plan["round"])

      fields = { "order_no" => order.order_no, "attempt_no" => plan["round"], "taker_id" => plan["from_id"],
        "from_id" => plan["from_id"], "from_at" => plan["from_at"], "to_id" => plan["taker_id"], "to_at" => plan["at"],
        "before" => "received", "after" => "applied", "version" => last["version"] }
      return unless event.details.except("booking_reminder") == fields && last.slice(*fields.keys) == fields &&
        Taker.live.exists?(id: plan["from_id"], user_id: owner, status: [ 1, 4 ]) &&
        accepted?(order, event, owner, plan)

      if plan["from_id"] == order.taker_id
        RESCHEDULED if plan["user_id"] == owner && plan["from_at"] != plan["at"] &&
          order.assignment["attempt_no"] == plan["round"] && PatientOrders.facts(order).eligible
      elsif plan["user_id"] != owner && replacement?(order, event, plan)
        RELEASED
      end
    end

    def self.replacement?(order, event, plan)
      attempt = order.assignment["attempt_no"]
      return false unless order.assignment["kind"] == "confirmed" && attempt.is_a?(String) && BusinessNumber::FORMAT.match?(attempt) &&
        attempt != plan["round"] && (order.invited?(attempt) || PatientOrders.facts(order).eligible) &&
        Taker.live.exists?(id: order.taker_id, user_id: plan["user_id"])
      Log.where(category: "appointment", target_type: "Order", target_id: order.id, source: "user",
        action: "appointment.invited", status: "success", actor_type: "User", actor_id: order.user_id)
        .where("id > ?", event.id).where("details @> ?::jsonb", {
          order_no: order.order_no, taker_id: order.taker_id, attempt_no: attempt, kind: "confirmed"
        }.to_json).exists?
    end
    private_class_method :replacement?

    def self.accepted?(order, event, owner, plan)
      Log.where(category: "appointment", target_type: "Order", target_id: order.id, source: "user",
        action: "appointment.accepted", status: "success", actor_type: "User", actor_id: owner)
        .where("id < ?", event.id).where("details @> ?::jsonb", {
          order_no: order.order_no, taker_id: plan["from_id"], attempt_no: plan["round"]
        }.to_json).exists?
    end
    private_class_method :accepted?
  end
end
