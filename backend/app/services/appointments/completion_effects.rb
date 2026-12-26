module Appointments
  # Records entitlement to settlement, not a transfer. The appointment and
  # each paid, actually served supplement have independent amounts and dates.
  module CompletionEffects
    private

    def finding = @order.fulfillment["termination"] || {}

    def finish!(now)
      @ledger.paid.each do |row|
        OvertimeRules.verify_segment!(@order, row)
        unless row.payment["transaction_no"].present? && row.paid == row.payable && row.payment["paid_cents"] == row.paid &&
            row.status == "pending_completion" && Time.zone.iso8601(row.fulfillment.fetch("ended_at")) <= Time.zone.iso8601(@order.fulfillment.fetch("ended_at"))
          raise Catalog::Error, "请核实加时实际履行和收款"
        end
        complete(row, now, row.details["extra_review"] || {})
        row.save!
      end
      complete(@order, now, finding)
      @order.details["benefits"] = { "state" => "pending" }
      @order.save!
      if finding["pass"] == "return"
        return_pass!
        @order.details["benefits"] = { "state" => "returned" }
      end
      refresh!
    end

    def return_pass!
      entry = PassEntry.lock.find_by!(id: order.fulfillment.fetch("pass_entry_id"), user_id: order.user_id,
        number: order.order_no, kind: "use", state: "confirmed", units: 1)
      progressed = MarketingEvent.where(pass_entry: entry, action: %w[use complete]).where("result->>'progress' = 'true'").exists?
      Marketing::Passes.return_use!(entry: entry, actor: @actor, review_actor: (@actor if progressed), review: self, reason: "核实原单履约后退次")
    end

    def refresh!(review_only: false)
      # A base-service review rechecks only its own unsettled commission.
      # Existing completion jobs own all other effects.
      return pause!(@order, finding) if review_only

      @ledger.rows.select { |row| row.status == "completed" }.each do |row|
        OvertimeRules.verify_segment!(@order, row)
        pause!(row, row.details["extra_review"] || {})
        if row.changed?
          row.save!
          @order.details["last_segment_review"] = { "id" => row.id, "at" => Time.current.iso8601(6) }
        end
      end
      pause!(@order, finding)
      apply_benefits! if @order.details.dig("benefits", "state") == "pending" && !outstanding?(@order, finding)
      @order.details["completion_retry"] = @order.details.dig("benefits", "state") == "pending"
    end

    def complete(row, now, finding)
      terms = row.checkout["commission"] || {}
      amount = finding["commission_cents"] || calculated(row)
      adjustment = service_adjustment(row)
      amount = adjustment["commission_cents"] if adjustment["commission_action"] == "retain"
      days = terms["settle_days"]
      valid = amount.is_a?(Integer) && amount >= 0 && days.is_a?(Integer) && days >= 0
      row.details["commission_payee_id"] = @order.assignment.fetch("taker_user_id")
      row.details["commission"] = { "status" => valid ? "pending" : "review", "cents" => amount,
        "taker_id" => @order.taker_id, "basis" => row.item["price"], "settle_at" => ((now + days.days).iso8601(6) if valid) }.compact
      row.details["commission"]["status"] = "void" if adjustment["commission_cents"] == 0
      row.assign_attributes(status: "completed", completed_at: now)
    end

    def calculated(row)
      row.supplement? ? OvertimeLedger.estimated_commission(row) : InvitationAccess.estimate(row)&.fetch(:cents)
    end

    def outstanding?(row, finding)
      row.refunded < finding["refund_target"].to_i || CompletionClock.new(row, []).cases(row).any?
    end

    def service_adjustment(row)
      # Applications may be approved out of submission order. Each successful
      # transfer strictly increases the original's cumulative refunded amount.
      return OvertimeLedger.adjustment(row) if row.supplement?
      entries = row.service_refunds.filter_map { |r| r.dig("applied", "commission") if r["status"] == "succeeded" }
      entries.max_by { |entry| entry.fetch("refunded_cents") } || {}
    end

    def pause!(row, finding)
      commission = row.details["commission"]
      # A later dispute requires a settlement review even after withdrawal.
      return unless commission && commission["status"].in?(%w[pending paused])
      if ComplaintCase.for_row(row).present? && CommissionCheck.recheck_cases?(row)
        commission["status"] = "paused"
        return
      end
      last = row.details.fetch("commission_adjustments", []).last
      if last && (last["refunded"] == row.refunded || last["decision"] == "pause")
        commission["status"] = "paused" if last["decision"] == "pause" || outstanding?(row, finding)
        return
      end
      decision = service_adjustment(row)
      if outstanding?(row, finding) || decision["commission_action"] == "review"
        commission["status"] = "paused"
      elsif decision["commission_action"] == "retain" && commission["cents"] == decision["commission_cents"]
        commission["status"] = "pending"
      elsif row.refunded.positive? && !finding.key?("commission_cents")
        commission["status"] = "paused"
      end
    end

    def apply_benefits!
      if @order.checkout["choice"] == "card"
        entry = PassEntry.lock.find_by!(id: @order.fulfillment["pass_entry_id"], number: @order.order_no,
          state: "confirmed", user_id: @order.user_id, kind: "use")
        PeizhenPlans.complete!(entry: entry, app: @order.app)
        @order.details["benefits"] = { "state" => "redemption", "entry_id" => entry.id }
      else
        total = MarketingEvent.where(kind: "checkout", action: "refund", user_id: @order.user_id)
          .where("facts->>'original' = ?", @order.order_no).sum("(result->>'refunded')::bigint").to_i
        return unless total == @order.refunded
        event = PeizhenCheckout.complete!(user: @order.user, number: @order.order_no)
        @order.details["benefits"] = event.result.slice("net", "grant", "membership").merge("state" => "checked")
      end
    end
  end
end
