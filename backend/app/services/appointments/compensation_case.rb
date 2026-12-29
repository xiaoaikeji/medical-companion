module Appointments
  # Cancellation releases the live assignment. Only its accepted round,
  # archived arrival and original authenticated events can prove a claim.
  class CompensationCase
    def self.snapshot(details)
      [ details.fetch("cancellation", {}).slice("initiator_id", "initiator_type", "reason", "requested_at", "closed_at",
        "attempt_no", "taker_id", "taker_user_id"), details["assignment"], details["arrival_history"],
        details["fulfillment_events"], details.dig("unfulfilled", "reason"), details.fetch("fulfillment", {}).except("compensations") ]
    end

    def self.accepted?(row)
      facts = row.cancellation
      id = facts["taker_user_id"]
      round = facts["attempt_no"]
      id.is_a?(Integer) && id.positive? && id != row.user_id && facts["taker_id"].present? && round.present? &&
        row.assignment.values_at("status", "attempt_no", "invited_taker_id", "taker_user_id") == [ "cancelled", round, facts["taker_id"], id ] &&
        Log.where(category: "appointment", target_type: "Order", target_id: row.id, source: "user", action: "appointment.accepted", actor_type: "User",
          actor_id: id, status: "success").where("details @> ?::jsonb", facts.slice("attempt_no", "taker_id").merge("order_no" => row.order_no).to_json).exists?
    end

    def initialize(row)
      @row, @facts = row, row.cancellation
      @events = row.details.fetch("fulfillment_events", [])
      @history = row.details.fetch("arrival_history", [])
    end

    def arrival
      @history.reverse.find { |item| item["attempt_no"] == @facts["attempt_no"] && item["taker_id"] == @facts["taker_id"] }
    end

    def verify!(departed = nil)
      accepted = time(@row.assignment, "accepted_at")
      requested = time(@facts, "requested_at")
      closed = time(@facts, "closed_at")
      unless @row.status == "cancelled" && !@row.supplement? && !@row.taker_id && !@row.completed_at &&
          @row.payment_status.in?(%w[paid covered]) && !@row.details["commission"] && !@row.fulfillment["started_at"] &&
          @history.none? { |h| h["started_at"] } && @events.none? { |e| e["action"].in?(%w[started assisted]) } &&
          @row.details.dig("unfulfilled", "reason") == @facts.fetch("reason") && accepted <= requested &&
          requested <= closed && closed <= Time.current && self.class.accepted?(@row) && cancellation?(requested) &&
          Log.where(target_type: "Order", target_id: @row.id, category: "appointment", action: "appointment.cancel_confirmed", status: "success")
            .where("details @> ?::jsonb", @facts.slice("attempt_no", "taker_id", "reason").to_json).exists?
        raise Patients::Denied
      end
      # Compare the declared departure at second precision. Original timestamps
      # stay intact for review, including the ordering of system events above.
      if departed && (!departed.to_i.between?(accepted.to_i, requested.to_i) ||
          (arrival&.dig("arrived_at") && departed.to_i > time(arrival, "arrived_at").to_i))
        raise Catalog::Error, "出发时间不能早于本人接单，也不能晚于到场或取消申请。同一秒内可提交凭证核实。"
      end
    rescue ArgumentError, TypeError, KeyError, NoMethodError
      raise Patients::Denied
    end

    private

    def time(data, key) = Time.iso8601(data.fetch(key))

    def cancellation?(requested)
      reason = @facts["reason"]
      if @facts["initiator_type"] == "user"
        return @facts["initiator_id"] == @row.user_id && Cancellation::REASONS.key?(reason)
      end
      return false unless @facts["initiator_type"] == "admin" && @facts["note"].present? && arrival &&
        @events.any? { |e| e["action"] == reason && e["attempt_no"] == @facts["attempt_no"] &&
          e["actor"] == "Admin" && e["actor_id"] == @facts["initiator_id"] }

      if reason == "absent"
        review = arrival.dig("absence", "review")
        return false unless arrival.dig("absence", "state") == "absent" && arrival["state"] == "confirmed" &&
          time(arrival, "arrived_at") <= time(arrival, "checked_in_at") &&
          time(arrival, "report_at") <= time(arrival.fetch("absence"), "at") && time(arrival.fetch("absence"), "at") <= requested &&
          @events.any? { |e| e["action"] == "absence_reported" && e["attempt_no"] == @facts["attempt_no"] && e["actor_id"] == @facts["taker_user_id"] }
        operation = "absent"
      elsif reason == "cancel_before_start"
        review = arrival["cancellation"]
        operation = "cancel"
      else
        return false
      end
      review && review["admin_id"] == @facts["initiator_id"] && review["note"].present? &&
        review["checks"] == Fulfillment::CHECKS.fetch(operation) && time(review, "at") <= requested
    end
  end
end
