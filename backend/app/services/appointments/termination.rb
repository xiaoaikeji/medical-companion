module Appointments
  # Only included by the locked completion service. No public constructor for
  # a staff decision or for any individual ledger change.
  module Termination
    def segment!(note, segment:, refund:, commission:, **)
      @now = Time.current.floor(6)
      row = @ledger.rows.find { |r| r.id == segment }
      raise Catalog::Error, "请先核实本段实际起止和补款" unless @order.status == "pending_completion" &&
        row && row.status == "pending_completion" && row.details["partial"] && row.payment_status == "paid" &&
        row.refund_status == "none" && !row.payment_review? && row.details.dig("extra_review", "decision") == "partial" &&
        !row.details["extra_review"].key?("commission_cents")
      OvertimeRules.verify_segment!(@order, row)
      row.details["extra_review"].merge!(amounts(row, refund, commission), "finding" => evidence(note))
      row.save!
      record!("extra_decided")
      sync!
    end

    def resolve!(result, note, refund: nil, commission: nil, pass: nil, responsibility: nil, **)
      @now = Time.current.floor(6)
      termination = @order.fulfillment["termination"]
      raise Catalog::Error, "请核实中断记录" unless @order.status == "pending_completion" && termination && !termination["result"]
      unless CompletionClock.new(@order, @ledger.rows).blockers == [ "interruption" ]
        raise Catalog::Error, "请先核实关联争议、收款或加时"
      end
      Settlement.new(@order).verify_settled!(redeemed: true)
      termination.merge!(evidence(note), "result" => result)
      if result == "partial"
        raise Catalog::Error, "请核实实际履行时长" unless Time.zone.iso8601(@order.fulfillment["ended_at"]) > Time.zone.iso8601(@order.fulfillment["started_at"])
        if card?
          raise Catalog::Error, "请单独核实是否退次" unless pass.in?(%w[keep return])
          termination["pass"] = pass
        end
        termination.merge!(amounts(@order, refund, commission))
        finalize!("partial", @now)
      else
        correct!(responsibility)
      end
    end

    private

    def card? = @order.checkout["choice"] == "card"

    def evidence(note)
      { "evidence" => note, "reviewer_id" => @actor.id, "closed_at" => @now.iso8601(6) }
    end

    def amounts(row, refund, commission)
      cents = money(refund)
      raise Catalog::Error, "核退金额超过本笔可退金额" if cents > row.paid - row.refunded
      { "refund_due" => cents, "refund_target" => row.refunded + cents, "commission_cents" => money(commission) }
    end

    def money(value)
      raise Catalog::Error, "请填写非负金额，最多两位小数" unless value.is_a?(String) && value.match?(/\A\d{1,12}(?:\.\d{1,2})?\z/)
      (BigDecimal(value) * 100).to_i
    end

    def correct!(responsibility)
      raise Catalog::Error, "有加时履行记录，不能按未履约取消" if @ledger.rows.any? { |row| row.fulfillment["started_at"] }
      @order.fulfillment.except!("completion_blocks")
      @order.fulfillment["state"] = "corrected"
      party = "unknown"
      pending = @order.checkout["coupon_id"].present? || @order.checkout["points"].to_i.positive?
      if card?
        return_pass!
        @order.fulfillment["termination"]["pass"] = "return"
      elsif pending && @order.paid.zero?
        raise Catalog::Error, "请核实权益退回责任" unless responsibility.in?(%w[platform user])
        Marketing::Checkout.refund!(user: @order.user, number: @order.order_no, refund: "undo.#{@order.order_no}",
          outcome: "success", cents: 0, responsibility: responsibility.to_sym)
        party = responsibility
        pending = false
      end
      @order.details["unfulfilled"] = { "reason" => "误触开始，核实未履约", "at" => @now.iso8601(6),
        "refund_due" => @order.paid - @order.refunded, "benefits_pending" => pending, "pass_entry_id" => @order.fulfillment["pass_entry_id"] }.compact
      @order.status = "cancelled"
      Cancellation.capture!(@order, @actor, "not_started", @order.fulfillment.dig("termination", "evidence"), party: party)
      record!("not_started")
      Cancellation.finish!(@order)
      @order.lock_version
    end
  end
end
