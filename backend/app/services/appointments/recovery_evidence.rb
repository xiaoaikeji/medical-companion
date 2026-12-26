module Appointments
  # Only a verified after-sales case for this exact receipt can supply the
  # dispute date. A channel retry is not a second dispute.
  class RecoveryEvidence
    def initialize(row)
      @row = row
      @extra = row.supplement?
      @items = @extra ? row.overtime_refunds : row.service_refunds
      @logs = Log.where(category: "appointment", status: "success", target_type: "Order",
        target_id: @extra ? row.parent_order_id : row.id)
      @logs = @logs.where("details->>'number' = ?", row.order_no) if @extra
    end

    def available
      @items.filter_map { |item| facts(item) if item["status"] == "succeeded" }
    end

    def find!(number)
      item = @items.find { |refund| refund["refund_no"] == number }
      (item && facts(item)) || raise(Catalog::Error, "请核实本笔责任、原始争议时间和成功售后凭证")
    end

    private

    def facts(item)
      return unless @row.payment_status == "paid" && !@row.payment_review? && @row.payment["paid_cents"] == @row.paid &&
        @row.payment["trade_state"] == "SUCCESS" && @row.paid == @row.payable && @row.refunded <= @row.paid &&
        @items.select { |entry| entry["status"] == "succeeded" }.sum { |entry| entry.fetch("amount_cents") } == @row.refunded
      reviewed = item.fetch("review")
      applied = item.dig("applied", "commission")
      plan = item.dig("approval", "actions")
      amount = plan.fetch("commission_cents")
      party = item["responsibility"]
      return unless item["status"] == "succeeded" && item["attempted"] && !item["issue"] && item["verified_at"] &&
        item["channel_state"] == "SUCCESS" && item["channel_refund_no"].present? && item["payer_refund_cents"].is_a?(Integer) &&
        item["reviewer_id"] && item["reviewed_at"] == item.dig("approval", "approved_at") && reviewed["party"] == party &&
        Cancellation::PARTIES.except("unknown").key?(party) && RefundReview.note_for(@row, item) != "核准理由待核实" &&
        reviewed.dig("commission", "paid") && reviewed.dig("commission", "cap") == @row.details.dig("commission", "cents") &&
        plan["amount_cents"] == item["amount_cents"] && item["amount_cents"].positive? && plan["commission_action"] == "proposal" &&
        amount.is_a?(Integer) && amount.between?(0, reviewed.dig("commission", "cap")) && applied &&
        applied.slice("commission_action", "commission_cents") == plan.slice("commission_action", "commission_cents") &&
        @row.refunded >= applied.fetch("refunded_cents") && approved?(item)

      original = root(item)
      stamp = original.fetch("requested_at")
      logged = logs_for(original, @extra ? "extra_refund" : "service_refund")
        .where(source: "user", actor_type: "User", actor_id: @row.user_id).sole
      return unless stamp == original.dig("suggestion", "calculated_at") && Time.iso8601(stamp) <= logged.created_at &&
        logged.created_at <= Time.iso8601(item.fetch("reviewed_at")) && logged.created_at <= Time.current
      ComplaintLink.origin(@row, { "refund_no" => item["refund_no"], "first_no" => original["refund_no"], "disputed_at" => stamp,
        "event_id" => logged.id, "party" => party, "suggested_cents" => amount })
    rescue KeyError, ArgumentError, TypeError, NoMethodError, ActiveRecord::RecordNotFound, ActiveRecord::SoleRecordExceeded
      nil
    end

    def approved?(item)
      cents = item["amount_cents"]
      receipt = @extra ? { amount_cents: cents } : { cents: cents }
      logs_for(item, @extra ? "extra_approved" : "service_approved")
        .where("details @> ?::jsonb", { amount_cents: cents }.to_json)
        .exists?(source: "admin", actor_type: "Admin", actor_id: item["reviewer_id"]) &&
        logs_for(item, @extra ? "extra_refund_succeeded" : "refund_succeeded")
          .where("details @> ?::jsonb", receipt.to_json).exists?(source: "system")
    end

    def logs_for(item, action)
      @logs.where(action: "appointment.#{action}").where("details->>'refund_no' = ?", item.fetch("refund_no"))
    end

    def root(item)
      history = @items.index_by { |entry| entry.fetch("refund_no") }
      raise KeyError unless history.size == @items.size
      reader = @extra ? OvertimeRefund : ServiceRefund
      reason = reader.reason_for(@row, item)
      loop do
        raise KeyError unless reason.present? && reader.reason_for(@row, item) == reason && item["applicant_id"] == @row.user_id &&
          item["payment_no"] == @row.payment_no && item["transaction_no"] == @row.payment.fetch("transaction_no")
        return item unless item["previous_refund_no"]
        prior = history.delete(item["previous_refund_no"])
        raise KeyError unless prior && prior["status"] == "failed" && prior["channel_state"] == "CLOSED" &&
          prior["verified_at"] && item["reapplied_by"] && Time.iso8601(prior["requested_at"]) <= Time.iso8601(item["requested_at"]) &&
          logs_for(item, @extra ? "extra_reapplied" : "refund_reapplied").exists?(source: "admin", actor_type: "Admin", actor_id: item["reapplied_by"])
        item = prior
      end
    end
  end
end
