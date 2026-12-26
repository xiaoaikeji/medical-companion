module Appointments
  # Several audited paths can reach the same milestone. Keep the actual log
  # for verification, but use one switch, template and notice per milestone.
  class BuyerProgress
    ACTIONS = {
      "appointment.paid" => "appointment.paid",
      "appointment.started" => "appointment.started", "appointment.assisted" => "appointment.started",
      "appointment.confirmed" => "appointment.completed", "appointment.auto_completed" => "appointment.completed",
      "appointment.partial" => "appointment.completed"
    }.freeze

    def self.key_for(action) = ACTIONS.fetch(action, action)

    def initialize(order, log)
      @order, @log, @data = order, log, order.fulfillment
    end

    def occurred_at
      case ACTIONS.fetch(@log.action)
      when "appointment.paid" then @order.paid_at
      when "appointment.started" then time("started_at")
      when "appointment.completed" then @order.completed_at
      end
    end

    def current?
      at = occurred_at
      return false unless at && at <= @log.created_at && @log.created_at <= Time.current
      return paid? if @log.action == "appointment.paid"

      return false unless @order.scheduled_at && @order.taker_id && @order.assignment["attempt_no"].present?
      Completion.verify_round!(@order)
      ACTIONS.fetch(@log.action) == "appointment.started" ? started? : completed?
    rescue Patients::Denied, ArgumentError, KeyError, TypeError
      false
    end

    private

    def time(key) = Time.zone.iso8601(@data.fetch(key))

    def actor?(source, type = nil, id = nil)
      [ @log.source, @log.actor_type, @log.actor_id ] == [ source, type, id ]
    end

    def paid?
      payment = @order.payment
      actor?("system") && @order.status == "pending_confirmation" && Dispatch.cleared?(@order) &&
        @order.assignment["status"] != "accepted" && !@data["started_at"] && @order.cancellation.empty? &&
        @order.payment_status == "paid" && @order.payment_no.present? && @order.paid.positive? && @order.paid == @order.payable &&
        payment["trade_state"] == "SUCCESS" && payment["transaction_no"].present? && payment["paid_cents"] == @order.paid &&
        Time.iso8601(payment.fetch("paid_at")) == @order.paid_at &&
        @log.details.values_at("result", "payable", "paid", "issue") == [ "paid", @order.payable, @order.paid, nil ] &&
        !Log.where(category: "appointment", target_type: "Order", target_id: @order.id, status: "success",
          action: %w[appointment.accepted appointment.change_applied]).where("id > ?", @log.id).exists?
    end

    def started?
      return false unless @order.status == "in_service" && @data["state"] == "started" && !@data["ended_at"] &&
        PatientOrders.facts(@order).eligible && time("checked_in_at") <= occurred_at &&
        @log.details.values_at("attempt_no", "taker_id") == @data.values_at("attempt_no", "taker_id")

      if @log.action == "appointment.assisted"
        @log.actor_id.present? && actor?("admin", "Admin", @data.dig("assistance", "admin_id")) &&
          @data.dig("assistance", "checks") == Fulfillment::CHECKS.fetch("assist")
      else
        !@data["assistance"] && actor?("user", "User", @order.assignment["taker_user_id"])
      end
    end

    def completed?
      method = @data["completion_method"]
      return false unless @order.status == "completed" && @data["state"] == "completed" &&
        @log.action == "appointment.#{method}" && time("started_at") <= time("ended_at") && time("ended_at") <= occurred_at

      if method == "partial"
        time("started_at") < time("ended_at") && @data.dig("termination", "result") == "partial" && @log.actor_id.present? &&
          actor?("admin", "Admin", @data.dig("termination", "reviewer_id"))
      else
        !@data["termination"] && time("completion_submitted_at") == time("ended_at") &&
          (method == "confirmed" ? actor?("user", "User", @order.user_id) : actor?("system"))
      end
    end
  end
end
