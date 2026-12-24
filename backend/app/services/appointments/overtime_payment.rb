module Appointments
  # Adapter for the existing appointment checkout, notification and sweep.
  # Settlement of a supplement never reaches dispatch or marketing.
  class OvertimePayment
    def initialize(row)
      @row = row
      @parent = Order.appointments.lock.find_by!(id: row.checkout.fetch("parent_id"),
        user_id: row.user_id, patient_id: row.patient_id)
    end

    def check!
      rules = OvertimeRules.new(@parent)
      plan = rules.verify!(@row)
      unless @row.status == "pending_payment" && @row.details["extra_hold"] == plan.slice("start_at", "end_at") &&
          rules.quote(plan["minutes"], except: @row) == plan
        raise Catalog::Error, "加时占用已变化，请核实"
      end
    end

    def paid!(payment, time)
      reason = unavailable_reason
      details = @row.details.except("extra_hold")
      @parent.details.delete("overtime_problem") unless reason
      if reason
        details.merge!("extension_state" => "review", "reason" => reason)
      end
      @row.update!(payment: payment, status: "scheduled", payment_status: "paid", paid: @row.payable, paid_at: time, details: details)
      Overtime.record!(@parent, reason ? "extra_review" : "extra_paid", row: @row, note: reason)
    end

    def close!(payment)
      raise Payments::InvalidResult unless @row.status == "pending_payment" && @row.paid.zero?
      @row.update!(status: "cancelled", payment_status: "closed", details: @row.details.except("extra_hold"),
        payment: payment.except("issue", "closing").merge("closed_at" => Time.current.iso8601(6), "trade_state" => "CLOSED"))
      Overtime.record!(@parent, "extra_closed", row: @row)
    end

    private

    def unavailable_reason
      check!
      nil
    rescue Catalog::Error => error
      error.message
    rescue ActiveRecord::RecordNotFound, KeyError, ArgumentError
      "原承接身份、安排或凭据已变化，请核实"
    end
  end
end
