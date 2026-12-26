module Appointments
  # Only adjust this segment's unsettled entitlement. Never transfer money,
  # debit a settled commission or recalculate a fee from elapsed minutes.
  class OvertimeRefundRestoration
    def initialize(parent, row, item)
      @parent, @row, @item = parent, row, item
      @record = row.details["commission"]
      @actions = item.dig("approval", "actions")
    end

    def fingerprint
      Checkout.fingerprint([ @parent.taker_id, @parent.assignment["taker_user_id"], @parent.fulfillment["termination"],
        @row.status, @row.fulfillment, @row.details["extra_review"], @row.details["commission_payee_id"], @record,
        @row.details["extension_state"], @row.details["extra_hold"], @row.payment ].to_json)
    end

    def apply!
      return if @item.dig("applied", "commission")
      reason = difference
      if reason
        @item["follow_up"] = { "commission" => reason }
        return
      end
      action = @actions.slice("commission_action", "commission_cents")
      if @record && @record["status"].in?(%w[paused pending])
        case action["commission_action"]
        when "retain"
          @record["cents"] = action.fetch("commission_cents")
          @record["status"] = @record["cents"].zero? ? "void" : "paused"
        when "review"
          @record["status"] = "paused"
        end
      end
      @item["applied"] = { "commission" => action.merge("refunded_cents" => @row.refunded) }
      @item.delete("follow_up")
      release!
    end

    def release!
      return unless @record&.dig("status") == "paused"
      return if @row.details.fetch("commission_adjustments", []).last&.dig("decision") == "pause" ||
        CommissionCheck.recheck_cases?(@row)
      approved = OvertimeLedger.adjustment(@row)
      return unless @row.details["paused_for_extra_refund"] ||
        (approved["commission_action"] == "retain" && approved["commission_cents"] == @record["cents"])
      return if @row.refunded < @row.details.dig("extra_review", "refund_target").to_i ||
        approved["commission_action"] == "review" ||
        CompletionClock.new(@parent, []).cases(@row).any? || handover?
      @record["status"] = "pending"
      @row.details.delete("paused_for_extra_refund")
    end

    private

    def handover?
      [ @parent, @row ].any? { |r| r.assignment.dig("handover", "status") == "manual" }
    end

    def difference
      return "本段履行或佣金记录已变化，保留现状待复核" unless fingerprint == @item["dispatch_basis"]
      blocks = CompletionClock.new(@parent, []).cases(@row) - %w[refund extra]
      return "本段有争议或交接待核实" if handover? || blocks.any?
      return "本段有后续退款，请复核最新佣金" if @row.overtime_refunds.any? { |r|
        r != @item && r.dig("applied", "commission", "refunded_cents").to_i >= @row.refunded
      }
      OvertimeRules.verify_segment!(@parent, @row)
      nil
    rescue Catalog::Error, KeyError, TypeError, ArgumentError
      "请核实原预约与本段承接依据"
    end
  end
end
