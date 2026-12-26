module Appointments
  class OvertimeRefundReview
    INPUTS = %w[amount party commission pause_commission].freeze

    def self.preview(admin, id, segment:, number:, decision: "approve", changes: {})
      locked(admin, id, segment, number, decision) { |flow| flow.preview(changes) }
    end

    def self.decide!(admin, id, segment:, number:, ticket:, decision: "approve", changes: {}, note: nil)
      locked(admin, id, segment, number, decision) { |flow| flow.decide!(ticket, changes, note) }
    end

    def self.verify_approval!(parent, row, item)
      OvertimeRefundCheck.new(parent, row, item).verify! do |projection, actor, changes|
        new(parent, projection, actor, item.fetch("refund_no"), "approve").preview(changes, reservation: item.fetch("amount_cents"))
      end
    end

    def self.locked(admin, id, segment, number, decision)
      raise Catalog::Error, "请核对本段退款" unless number.is_a?(String) && Payments::NUMBER.match?(number) &&
        decision.in?(%w[approve reject])
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        orders = scope.appointments.where(id: Directory.id(id))
        raise Patients::Denied unless orders.exists?
        PaymentReceiver.locked(orders) do |parent|
          row = OvertimeLedger.new(parent).rows.find { |r| r.id == Directory.id(segment) }
          raise Patients::Denied unless row && scope.supplements.exists?(row.id)
          yield new(parent, row, actor, number, decision)
        end
      end
    end
    private_class_method :locked, :new

    def initialize(parent, row, actor, number, decision)
      @parent, @row, @actor, @number, @decision = parent, row, actor, number, decision
      @item = row.overtime_refunds.find { |item| item["refund_no"] == number }
      unless @item && @item["status"] == "requested" && @item["decision"] == "manual" && @item["requested_at"].present? &&
          @item.values_at("approval", "review", "issue", "attempted", "reviewed_at", "reviewer_id",
            "channel_refund_no", "refunded_at", "follow_up").all?(&:nil?)
        raise Catalog::Error, "本笔已办理或申请已变化，请查看最新进度"
      end
    end

    def preview(changes, reservation: nil)
      unless changes.is_a?(Hash) && (changes.keys - INPUTS).empty? && changes.values.all?(String) &&
          (@decision == "approve" || changes.empty?)
        raise Catalog::Error, "请核对本次审核内容"
      end
      cash = OvertimeRefund.review_basis!(@parent, @row, @item, reservation: reservation)
      basis = evidence(cash)
      if changes.key?("amount") && changes["amount"].blank?
        raise Catalog::Error, "请填写本段拟退金额后重新试算"
      end
      changes = changes.compact_blank
      defaults, actions = {}, {}
      if cash["usage"] == "unused" && (@decision == "reject" || changes.except("party").any?)
        raise Catalog::Error, "已确认未使用，须退清本段剩余实付"
      end
      if @decision == "approve"
        party = changes.fetch("party", "unknown")
        raise Catalog::Error, "请核实责任归属" unless Cancellation::PARTIES.key?(party)
        basis["party"] = party
        defaults["amount_cents"] = cash["suggested_cents"]
        amount = changes["amount"] ? cents(changes["amount"]) : defaults["amount_cents"]
        if amount && !amount.between?(1, cash["ceiling_cents"])
          raise Catalog::Error, "拟退金额须大于零，最多可退#{Yuan.format(cash['ceiling_cents'])}"
        end
        actions["amount_cents"] = amount
        commission(basis, defaults, actions, changes)
        basis["blocked"] = "前笔退款结果未明，请先核实后重新试算" if basis["uncertain"]
      end
      suggestion = { "actions" => defaults, "reason" => OvertimeRefund::BASIS.fetch(cash["basis"]) }
      proof = [ @actor.id, @parent.id, @row.id, @number, @decision, Checkout.fingerprint([ basis, suggestion, actions, changes.sort ].to_json) ]
      RefundReview::Quote.new(basis, suggestion, actions, verifier.generate(proof))
    end

    def decide!(ticket, changes, note)
      quote = preview(changes)
      proof = verifier.verified(ticket) if ticket.is_a?(String)
      unless proof && proof == verifier.verified(quote.ticket)
        raise Catalog::Error, "本段依据、占用或审核方案已变化，请核对最新试算后再确认"
      end
      approve = @decision == "approve"
      raise Catalog::Error, quote.basis["blocked"] if quote.basis["blocked"]
      raise Catalog::Error, "请填写拟退金额并重新试算" if approve && !quote.actions["amount_cents"]
      adjusted = approve && quote.actions != quote.suggestion["actions"]
      reason = (!approve || adjusted || note.present?) ? Change.note(note) : quote.suggestion.fetch("reason")
      stamp = Time.current.iso8601(6)
      encrypted = RefundReview.note_cipher.encrypt_and_sign(reason, purpose: [ @row.id, @number ].to_json)
      @item.merge!("reviewer_id" => @actor.id, "reviewed_at" => stamp, "review_note" => encrypted,
        "applied_cents" => @item.fetch("amount_cents"), "review" => quote.basis.merge("suggestion" => quote.suggestion))
      if approve
        @item.merge!("status" => "approved", "responsibility" => quote.basis.fetch("party"),
          "amount_cents" => quote.actions.fetch("amount_cents"),
          "approval" => { "method" => "manual", "approved_at" => stamp, "adjusted" => adjusted, "actions" => quote.actions })
      else
        @item["status"] = "rejected"
        release_if_clear!
      end
      @row.save!
      Overtime.record!(@parent, approve ? "extra_approved" : "extra_rejected", actor: @actor, row: @row, refund: @item)
      @item
    end

    private

    def verifier = Rails.application.message_verifier("overtime-refund-review")

    def cents(value)
      raise Catalog::Error, "请按元填写金额，最多两位小数" unless value.match?(/\A\d{1,17}(?:\.\d{1,2})?\z/)
      (BigDecimal(value) * 100).to_i
    end

    def blocks
      reasons = CompletionClock.new(@parent, []).cases(@row)
      reasons << "handover" if [ @parent, @row ].any? { |order| order.assignment.dig("handover", "status") == "manual" }
      reasons.uniq.sort
    end

    def release_if_clear!
      return if @row.refund_items.any? { |r| RefundBalance::OPEN.include?(r["status"]) }
      @row.refund_status = @row.refunded.positive? ? "partial" : "none"
      if @row.details["paused_for_extra_refund"] && @row.details.dig("commission", "status") == "paused" &&
          OvertimeLedger.adjustment(@row)["commission_action"] != "review" &&
          blocks.empty? && !CommissionCheck.recheck_cases?(@row) && @row.refunded >= @row.details.dig("extra_review", "refund_target").to_i
        @row.details["commission"]["status"] = "pending"
        @row.details.delete("paused_for_extra_refund")
      end
    end

    def evidence(cash)
      prior = @row.refund_items.excluding(@item)
      { "cash" => cash, "refund_no" => @number, "order_no" => @row.order_no, "payment_no" => @row.payment_no,
        "parent_id" => @parent.id, "user_id" => @row.user_id, "app_id" => @row.app_id, "taker_id" => @parent.taker_id,
        "request" => Checkout.fingerprint(@item.to_json), "applied_cents" => @item.fetch("amount_cents"),
        "service" => @row.fulfillment.slice("started_at", "ended_at"), "blocks" => blocks,
        "finding" => @row.details["extra_review"]&.slice("decision", "at", "admin_id", "refund_target", "commission_cents"),
        "prior" => prior.map { |r| r.slice("refund_no", "status", "amount_cents") },
        "uncertain" => prior.any? { |r| r["status"].in?(%w[processing unknown pending]) } }
    end

    def commission(basis, defaults, actions, input)
      if basis.dig("cash", "usage") == "unused"
        basis["commission"] = { "cap" => 0 }
        defaults.merge!("commission_action" => "void", "commission_cents" => 0)
        actions.merge!(defaults)
        return
      end
      record = @row.details["commission"]
      rate = @row.checkout.dig("commission", "overtime_bps")
      estimate = @row.details.dig("extra_review", "commission_cents")
      estimate ||= OvertimeLedger.estimated_commission(@row)
      prior = OvertimeLedger.adjustment(@row)
      estimate = prior["commission_cents"] if prior["commission_action"] == "retain"
      adjustment = @row.details.fetch("commission_adjustments", []).last
      estimate = adjustment["amount_cents"] if adjustment && adjustment["refunded"] == @row.refunded
      if record
        valid = @row.details["commission_payee_id"] == @parent.assignment["taker_user_id"] &&
          record["taker_id"] == @parent.taker_id && record["cents"] == estimate && record["status"].in?(%w[pending paused paid settled])
        estimate = nil unless valid
      elsif @row.status == "completed"
        estimate = nil
      end
      paid = record && record["status"].in?(%w[paid settled])
      held = @row.overtime_refunds.select { |r| r["status"] == "approved" }
        .filter_map { |r| r.dig("approval", "actions", "commission_cents") }.uniq
      basis["commission"] = { "cap" => estimate, "status" => record&.fetch("status", nil), "reserved" => held,
        "paid" => !!paid, "rate" => rate, "settle_at" => record&.dig("settle_at") }
      clear = basis["party"].in?(%w[user platform]) && (basis["blocks"] - [ "refund" ]).empty? && held.empty?
      suggested = estimate if clear
      value = input["commission"]
      pause = input["pause_commission"]
      raise Catalog::Error, "暂停结算时请留空保留金额" if pause && (pause != "1" || paid || value || !estimate)
      if value && (!estimate || basis["party"] == "unknown" || (basis["blocks"] - [ "refund" ]).any?)
        raise Catalog::Error, "请先核实本段佣金、责任和争议"
      end
      retained = value ? cents(value) : (suggested unless pause)
      raise Catalog::Error, "保留总额不能超过本段应得佣金" if retained && retained > estimate
      if retained && held.any? && held != [ retained ]
        raise Catalog::Error, "另有核准在途的本段保留总额，请核实"
      end
      [ [ defaults, suggested ], [ actions, retained ] ].each do |target, amount|
        target["commission_cents"] = amount
        target["commission_action"] = amount.nil? ? "review" : (paid ? "proposal" : "retain")
      end
    end
  end
end
