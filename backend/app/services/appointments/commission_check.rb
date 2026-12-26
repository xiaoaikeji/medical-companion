module Appointments
  # Reconstruct the entitlement from the accepted round, not the worker's
  # current profile. A check never mutates an order or resolves a case.
  class CommissionCheck
    STATES = { "pending" => "待结算", "paused" => "暂停", "review" => "待核实", "paid" => "已到账",
      "settled" => "已到账", "void" => "已作废" }.freeze
    OPEN = %w[pending paused review].freeze

    attr_reader :due, :estimate, :problems, :blocks

    def initialize(parent, row)
      @parent, @row = parent, row
      @data = parent.fulfillment
      @entry = row.details.fetch("commission", {})
      @terms = row.checkout&.dig("commission") || {}
      @finding = (row.supplement? ? row.details["extra_review"] : @data["termination"]) || {}
      @problems, @blocks = [], []
      check_cases
      check_person
      check_service
      check_terms
      check_segment if row.supplement?
      check_amount
    rescue ArgumentError, TypeError, KeyError, NoMethodError, RangeError
      @problems << "完单或计佣凭证不完整"
    end

    def clear? = problems.empty? && blocks.empty?

    def needs_review?
      return true if @entry["status"] != "pending"
      last = @row.details.fetch("commission_adjustments", []).last
      return true if last && last["decision"] == "pause"
      return true if @review && (!last || last["refunded"] != @row.refunded)
      self.class.recheck_cases?(@row)
    end

    def self.cases(row)
      data = row.details.slice("complaints", "disputes", "risks")
      data["complaints"] = ComplaintCase.for_row(row) if data.key?("complaints")
      data.delete("complaints") if data["complaints"].blank?
      data
    end

    def self.case_revision(row)
      Checkout.fingerprint(cases(row).to_json)
    end

    def self.recheck_cases?(row)
      cases(row).compact_blank.any? && row.details.fetch("commission_adjustments", []).last&.dig("cases") != case_revision(row)
    end

    # Check the original cash/benefit evidence under lock. A returned pass
    # retains its original use event, but is no longer in the confirmed state.
    def verify_payment!
      if @row.payment_status == "paid"
        balance = RefundBalance.new(@row)
        unless [ nil, "refunded" ].include?(balance.reconcile)
          raise Catalog::Error, "本笔收退款未核清"
        end
        balance.verify_receipt!
      elsif @row.payment_status != "covered" || !@row.payable.zero? || !@row.paid.zero? ||
          @row.refunded.positive? || @row.refund_items.any? || time(@row.payment, "covered_at") > time(@data, "started_at")
        raise Catalog::Error, "本笔权益抵扣待核实"
      end
      if @parent.checkout["choice"] == "card"
        entry = PassEntry.lock.find_by!(id: @data.fetch("pass_entry_id"), user_id: @parent.user_id,
          number: @parent.order_no, kind: "use", units: 1)
        return verify_return!(entry) if entry.state == "returned"
      end
      Settlement.new(@parent).verify_settled!(redeemed: true)
    rescue Catalog::Error, KeyError, ArgumentError, TypeError, ActiveRecord::RecordNotFound, Marketing::Pending
      problems << "原单收款或权益结清凭证待核实"
    end

    private

    def verify_return!(entry)
      returned = @data.dig("termination", "pass") == "return" ||
        @parent.pass_returns.any? { |item| item["status"] == "succeeded" && item["entry_id"] == entry.id }
      Redemption.verify_use!(@parent, entry, "confirmed", Time.zone.iso8601(@data.fetch("started_at")), existing: true)
      unless returned && @parent.payment_status == "covered" && @parent.payment["covered_at"] &&
          @parent.checkout["price"] == @parent.item["price"] && @parent.item["code"] == entry.item &&
          MarketingEvent.exists?(pass_entry: entry, user_id: entry.user_id, kind: "plan", action: "return_use") &&
          MarketingEvent.exists?(pass_entry: entry, pass_card_id: entry.pass_card_id, user_id: entry.user_id,
            number: entry.number, kind: "plan", action: "use")
        raise Marketing::Pending
      end
    end

    def check_cases
      reasons = CompletionClock.new(@parent, []).cases(@row)
      @blocks.concat(reasons.map { |reason| CompletionClock::LABELS.fetch(reason) })
      @blocks << "交接收款人及金额待核实" if [ @parent, @row ].any? { |r| r.assignment["handover"].present? }
      @blocks << "核定退款尚未退清" if @row.refunded < @finding["refund_target"].to_i
      @blocks << "原单权益售后处理中" if (@row.pass_returns + @row.benefit_reviews).any? { |r| r["status"].in?(%w[requested pending]) }
      uncertain = @row.refund_items.any? do |refund|
        case refund["status"]
        when "succeeded" then false
        when "failed" then !refund["verified_at"] || refund["channel_state"] != "CLOSED"
        when "rejected" then !refund["reviewed_at"] || !refund["reviewer_id"]
        else true
        end
      end
      @blocks << "退款记录待核实" if uncertain && !reasons.include?("refund")
      %w[complaints disputes risks].each do |key|
        records = self.class.cases(@row)[key]
        next if records.blank?
        records = records.values if records.is_a?(Hash) && !records.key?("submitted_at")
        records = [ records ] unless records.is_a?(Array)
        if records.any? { |item| !item.is_a?(Hash) || !item["submitted_at"] }
          @blocks << "投诉或争议凭证待核实"
        end
      end
    end

    def check_person
      Completion.verify_round!(@parent)
      assignment = @parent.assignment
      payee = @row.details["commission_payee_id"]
      unless @parent.taker_id && assignment["invited_taker_id"] == @parent.taker_id &&
          @entry["taker_id"] == @parent.taker_id && assignment["attempt_no"].present? &&
          payee.is_a?(Integer) && payee.positive? && payee == assignment["taker_user_id"] && payee != @parent.user_id &&
          time(assignment, "accepted_at") <= time(@data, "started_at")
        @problems << "承接人员或原收款账号不一致"
      end
    rescue Patients::Denied
      @problems << "实际承接轮次待核实"
    end

    def check_service
      method = @data["completion_method"]
      started, ended = time(@data, "started_at"), time(@data, "ended_at")
      start = @parent.details.fetch("fulfillment_events").any? { |e| e["action"].in?(%w[started assisted]) && e["attempt_no"] == @data["attempt_no"] }
      event = @data.fetch("completion_events").find { |e| e["action"] == method }
      if !start || !event || !time(event, "at").between?(@parent.completed_at, Time.current) ||
          @parent.status != "completed" || @row.status != "completed" ||
          @parent.completed_at != @row.completed_at || @parent.completed_at > Time.current || @data["state"] != "completed" ||
          time(@data, "checked_in_at") > started || started >= ended || ended > @parent.completed_at ||
          (@parent.paid_at && @parent.paid_at > started) || @parent.cancellation.present?
        @problems << "签到、实际起止或完单记录待核实"
      end
      if method != "partial" && ended < started + @parent.item.fetch("duration").minutes
        agreement = @data["early_agreement"]
        unless agreement && agreement["scope"] == @data["scope"] && agreement["buyer_id"] == @parent.user_id &&
            time(agreement, "at") <= ended && time(agreement, "expected_end") >= started + @parent.item["duration"].minutes
          @problems << "提前结束的确认记录待核实"
        end
      end
      if method == "partial"
        result = @data.fetch("termination")
        @problems << "中断核定依据待核实" unless result["result"] == "partial" && evidence?(result) && event["actor_id"] == result["reviewer_id"]
      elsif !method.in?(%w[confirmed auto_completed]) || @data["termination"] || @data["completion_submitted_at"] != @data["ended_at"] ||
          (method == "confirmed" && event["actor_id"] != @parent.user_id) ||
          !@data.fetch("completion_events").any? { |e| e["action"] == "submitted" && e["actor_id"] == @parent.assignment["taker_user_id"] } ||
          !feedback_recorded?
        @problems << "服务反馈或确认完成依据待核实"
      end
    end

    # Check the recorded requirement and linked evidence without reading
    # medical notes or downloading attachments for a financial operation.
    def feedback_recorded?
      required = @data.fetch("feedback_required")
      return false unless [ true, false ].include?(required) && @parent.snapshot.fetch("feedback_required", required) == required
      return true unless required
      return true if @data["feedback"].is_a?(String) && @data["feedback"].present?

      ids = @data["feedback_photo_ids"]
      ids.is_a?(Array) && ids.any? && @parent.feedback_photos_attachments.where(id: ids).count == ids.size
    end

    def check_terms
      days = @terms["settle_days"]
      @due = time(@entry, "settle_at") if @entry["settle_at"]
      unless days.is_a?(Integer) && days >= 0 && @due && @due == @row.completed_at + days.days
        @problems << "成交结算周期或原到期时间待核实"
      end
      @estimate = if @row.supplement?
        OvertimeLedger.estimated_commission(@row)
      elsif @terms["mode"] == "fixed" || (@terms["mode"].in?([ nil, "rate" ]) && !@terms.key?("fixed_cents"))
        InvitationAccess.estimate(@row)&.fetch(:cents)
      end
      unless money?(@entry["basis"]) && @entry["basis"] == @row.item["price"] && money?(@estimate)
        @problems << "缺少可信的成交价或计佣规则"
      end
    end

    def check_segment
      plan = OvertimeRules.verify_segment!(@parent, @row)
      started, ended = time(@row.fulfillment, "started_at"), time(@row.fulfillment, "ended_at")
      events = @parent.details.fetch("overtime_events").select { |e| e["number"] == @row.order_no }
      unless events.any? { |e| e["action"] == "extra_entered" && e["actor_id"] == @row.details["commission_payee_id"] } &&
          events.any? { |e| e["action"] == "extra_ended" }
        @problems << "本段开始或结束记录待核实"
      end
      units = plan.fetch("units")
      partial = ended - started < plan.fetch("minutes").minutes
      unless units.is_a?(Integer) && units.positive? && plan["unit_cents"] == @parent.snapshot.dig("overtime", "unit_cents") &&
          plan["unit_minutes"] == @parent.snapshot.dig("overtime", "unit_minutes") &&
          units * plan["unit_cents"] == @row.paid && units * plan["unit_minutes"] == plan["minutes"] &&
          @row.paid.positive? && @row.paid == @entry["basis"] && @row.payment_status == "paid" &&
          @row.payment["transaction_no"].present? && @row.payment["paid_cents"] == @row.paid &&
          time(@row.payment, "paid_at") == @row.paid_at && @row.paid_at <= started &&
          @row.scheduled_at + plan["minutes"].minutes == time(plan, "end_at") &&
          started >= @row.scheduled_at && started < time(plan, "end_at") && started < ended && ended <= time(@data, "ended_at") &&
          !@row.details["extra_hold"] && !@row.details["extension_state"] && partial == @row.details["partial"] &&
          @terms == @parent.checkout.fetch("commission").slice("overtime_bps", "settle_days")
        @problems << "加时成交、付款或实际时段待核实"
      end
      valid = partial ? @finding["decision"] == "partial" && @finding["number"] == @row.order_no &&
        @finding["payment_no"] == @row.payment_no && evidence?(@finding.fetch("finding")) : @finding.empty?
      @problems << "本段履行及定额依据待核实" unless valid
    rescue Catalog::Error
      @problems << "补款与原单承接依据不一致"
    end

    def check_amount
      if @finding.present?
        unless money?(@finding["commission_cents"]) && money?(@finding["refund_due"]) &&
            @finding.fetch("refund_target").between?(@finding["refund_due"], @row.paid)
          @problems << "部分履行金额待核实"
        end
      end
      expected = @finding.fetch("commission_cents", @estimate)
      adjustments = @row.details.fetch("commission_adjustments", []).dup
      successes = @row.refund_items.select { |r| r["status"] == "succeeded" }
      cumulative = 0
      successes.sort_by { |r| r.dig("applied", "commission", "refunded_cents").to_i }.each do |refund|
        expected = reviewed_amount(adjustments, cumulative, expected)
        action = refund.dig("applied", "commission")
        plan = refund.dig("approval", "actions")
        cumulative += refund.fetch("amount_cents")
        unless action && plan && refund["kind"] == (@row.supplement? ? "overtime" : "service") &&
            refund["payment_no"] == @row.payment_no && refund["transaction_no"] == @row.payment["transaction_no"] &&
            refund["applicant_id"] == @row.user_id && refund["reviewed_at"] && refund.dig("approval", "approved_at") == refund["reviewed_at"] &&
            plan["amount_cents"] == refund["amount_cents"] && refund["verified_at"] && refund["channel_state"] == "SUCCESS" && refund["channel_refund_no"].present? &&
            refund["payer_refund_cents"].is_a?(Integer) && refund["attempted"] && refund["reviewer_id"] && action["refunded_cents"] == cumulative &&
            action.slice("commission_action", "commission_cents") == plan.slice("commission_action", "commission_cents")
          @problems << "退款成功凭证与佣金核准结果待核实"
          next
        end
        @review = action["commission_action"] == "review"
        next if @review
        amount = action["commission_cents"]
        if action["commission_action"] == "retain" && money?(amount) && money?(expected) && amount <= expected
          expected = amount
        else
          @problems << "退款核定保留额待核实"
        end
      end
      @problems << "累计退款与成功记录不符" unless cumulative == @row.refunded
      expected = reviewed_amount(adjustments, cumulative, expected)
      @problems << "复核与累计退款不符" if adjustments.any?
      @problems << "核定应得与依据不符" unless money?(@entry["cents"]) && @entry["cents"] == expected
    end

    # Reapply independent decisions at their exact cumulative refund position.
    # In particular a pause can never legitimize an incorrect earlier amount.
    def reviewed_amount(history, cumulative, expected)
      while history.first && history.first["refunded"] == cumulative
        item = history.shift
        after = item.fetch("amount_cents")
        unless money?(expected) && item["before_cents"] == expected && money?(after) && after <= expected &&
            item["reviewer_id"] && CommissionReview.reason(@row, item).present?
          @problems << "复核依据或前后金额待核实"
        end
        expected = after
      end
      expected
    end

    def time(data, key) = Time.iso8601(data.fetch(key))
    def evidence?(data) = data["reviewer_id"].present? && data["closed_at"].present? && data["evidence"].present?
    def money?(value) = value.is_a?(Integer) && value >= 0
  end
end
