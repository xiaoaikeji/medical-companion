module Appointments
  # Approval reserves the reviewed plan on the application. It never invokes
  # a payment receiver or settles a benefit.
  class ServiceRefundReview
    INPUTS = %w[amount party return_points coupon_action revoke_points level commission pause_commission].freeze
    RESULTS = { "approved" => "核准待出款", "rejected" => "已驳回", "processing" => "退款中",
      "succeeded" => "已退款", "failed" => "退款失败", "unknown" => "待核账" }.freeze

    def self.preview(admin, id, number:, decision: "approve", changes: {})
      locked(admin, id, number, decision) { |flow| flow.preview(changes) }
    end

    def self.decide!(admin, id, number:, ticket:, decision: "approve", changes: {}, note: nil)
      locked(admin, id, number, decision) { |flow| flow.decide!(ticket, changes, note) }
    end

    # Replay an immutable application on a fresh, locked projection. Later
    # approvals reserve cash but cannot take the earlier plan's batch shares.
    def self.verify_approval!(order, item)
      ServiceRefundCheck.new(order, item).verify! do |row, actor, changes|
        new(row, actor, item["refund_no"], "approve").preview(changes)
      end
    end

    def self.locked(admin, id, number, decision)
      raise Catalog::Error, "请核对本笔退款" unless number.is_a?(String) && Payments::NUMBER.match?(number) &&
        decision.in?(%w[approve reject])
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        orders = scope.appointments.where(id: Directory.id(id))
        raise Patients::Denied unless orders.exists?
        PaymentReceiver.locked(orders) { |order| yield new(order, actor, number, decision) }
      end
    end
    private_class_method :locked, :new

    def initialize(order, actor, number, decision)
      @order, @actor, @number, @decision = order, actor, number, decision
      @item = order.service_refunds.find { |row| row["refund_no"] == number }
      unless @item && @item["status"] == "requested" && @item["decision"] == "manual" &&
          @item["requested_at"].present? && @item.values_at("review", "approval", "issue", "attempted", "reviewed_at",
            "reviewer_id", "channel_refund_no", "refunded_at", "follow_up").all?(&:nil?)
        raise Catalog::Error, "本笔已办理或申请已变化，请查看最新进度"
      end
    end

    def preview(changes)
      unless changes.is_a?(Hash) && (changes.keys - INPUTS).empty? && changes.values.all? { |v| v.is_a?(String) } &&
          (@decision == "approve" || changes.empty?)
        raise Catalog::Error, "请核对本次审核内容"
      end
      changes = changes.compact_blank
      cash = ServiceRefund.review_basis!(@order, @item)
      basis = evidence(cash)
      if @decision == "approve"
        party = changes.fetch("party", "unknown")
        raise Catalog::Error, "请核对责任" unless Cancellation::PARTIES.key?(party)
        basis["party"] = party
        amount = changes["amount"] ? cents(changes["amount"]) : cash["suggested_cents"]
        if amount && !amount.between?(1, cash.fetch("ceiling_cents"))
          raise Catalog::Error, "拟退金额应大于零且不超过本次上限"
        end
        defaults = { "amount_cents" => cash["suggested_cents"] }
        actions = ServiceRefundBenefits.new(@order, basis, defaults).project(changes, amount)
        commission(basis, defaults, actions, changes["commission"], changes["pause_commission"])
        basis["blocked"] = "请先核实前笔退款结果，再重新试算" if basis["uncertain"]
      else
        defaults = actions = {}
      end
      suggestion = { "actions" => defaults, "reason" => ServiceRefund::BASIS.fetch(cash["basis"]) }
      proof = [ @actor.id, @order.id, @number, @decision,
        { "原支付或占用" => digest(cash), "积分或券" => digest(basis.slice("points", "grant", "coupon")),
          "会员进度" => digest(basis["level"]), "佣金" => digest(basis["commission"]),
          "原单依据或方案" => digest([ basis, suggestion, actions ]) } ]
      RefundReview::Quote.new(basis, suggestion, actions, verifier.generate(proof))
    end

    def decide!(ticket, changes, note)
      quote = preview(changes)
      proof = verifier.verified(ticket) if ticket.is_a?(String)
      fresh = verifier.verified(quote.ticket)
      unless proof && proof == fresh
        fields = if proof && proof.first(4) == fresh.first(4)
          fresh.last.keys.select { |field| fresh.last[field] != proof.last[field] }
        end
        raise Catalog::Error, "#{fields&.first || '审核依据'}已变化，请核对最新试算后再确认"
      end
      approve = @decision == "approve"
      raise Catalog::Error, "请填写本次拟退金额并重新试算" if approve && !quote.actions["amount_cents"]
      raise Catalog::Error, quote.basis["blocked"] if quote.basis["blocked"]
      adjusted = approve && quote.actions != quote.suggestion["actions"]
      reason = if !approve || adjusted || note.present?
        Change.note(note)
      else
        quote.suggestion.fetch("reason")
      end
      stamp = Time.current.iso8601(6)
      encrypted = RefundReview.note_cipher.encrypt_and_sign(reason, purpose: [ @order.id, @number ].to_json)
      @item.merge!("reviewer_id" => @actor.id, "reviewed_at" => stamp, "review_note" => encrypted,
        "applied_cents" => @item.fetch("amount_cents"), "review" => quote.basis.merge("suggestion" => quote.suggestion))
      if approve
        @item.merge!("status" => "approved", "responsibility" => quote.basis.fetch("party"),
          "amount_cents" => quote.actions.fetch("amount_cents"),
          "approval" => { "method" => "manual", "approved_at" => stamp, "adjusted" => adjusted, "actions" => quote.actions })
      else
        @item["status"] = "rejected"
        unless @order.refund_items.any? { |row| RefundBalance::OPEN.include?(row["status"]) }
          @order.refund_status = @order.refunded.positive? ? "partial" : "none"
        end
      end
      @order.save!
      Completion.recheck!(@order.id, review_only: true)
      Log.record!(source: "admin", actor: @actor, target: @order, category: "appointment",
        action: approve ? "appointment.service_approved" : "appointment.service_rejected",
        details: { order_no: @order.order_no, refund_no: @number, requested_cents: @item["requested_cents"],
          amount_cents: approve ? @item["amount_cents"] : 0, adjusted: adjusted,
          suggested_cents: quote.basis.dig("cash", "suggested_cents"), basis: quote.basis.dig("cash", "basis") })
      @item
    end

    private

    def verifier = Rails.application.message_verifier("appointment-service-review")
    def digest(value) = Checkout.fingerprint(value.to_json)

    def cents(value)
      raise Catalog::Error, "请按元填写金额，最多两位小数" unless value.match?(/\A\d{1,17}(?:\.\d{1,2})?\z/)
      (BigDecimal(value) * 100).to_i
    end

    def evidence(cash)
      data = @order.fulfillment
      { "cash" => cash, "refund_no" => @number, "order_no" => @order.order_no, "payment_no" => @order.payment_no,
        "user_id" => @order.user_id, "app_id" => @order.app_id, "receipt" => digest(@order.payment),
        "request" => digest(@item), "applied_cents" => @item.fetch("amount_cents"), "status" => @order.status, "taker_id" => @order.taker_id,
        "service" => data.slice("attempt_no", "checked_in_at", "started_at", "ended_at", "completion_method"),
        "interruption" => data["termination"]&.slice("refund_target", "commission_cents", "reviewer_id", "closed_at"),
        "service_proof" => digest([ @order.completed_at, data["termination"], @order.assignment["taker_user_id"] ]),
        "uncertain" => @order.refund_items.any? { |other| other["status"].in?(%w[unknown processing]) },
        "blocks" => CompletionClock.new(@order, []).cases(@order).uniq.sort,
        "prior" => @order.refund_items.excluding(@item).map { |r| r.slice("refund_no", "status", "amount_cents") } }
    end

    def commission(basis, defaults, actions, input, pause)
      record = @order.details["commission"]
      estimate = InvitationAccess.estimate(@order)&.fetch(:cents)
      data = basis["commission"] = { "estimate" => estimate, "status" => record&.fetch("status", nil),
        "settle_at" => record&.fetch("settle_at", nil), "original" => record&.fetch("cents", nil) }
      valid = record && @order.details["commission_payee_id"] == @order.assignment["taker_user_id"] &&
        record["taker_id"] == @order.taker_id && record["cents"].is_a?(Integer) && record["cents"] >= 0
      paid = valid && record["status"].in?(%w[paid settled])
      known = valid && (paid || record["status"].in?(%w[paused pending]))
      cap = known ? record["cents"] : (estimate if @order.status == "pending_completion")
      if input && !paid && basis["party"] == "unknown"
        raise Catalog::Error, "请先核实责任，未明确前继续暂停佣金结算"
      end
      data["cap"] = cap
      data["paid"] = paid
      prior = @order.service_refunds.select { |item| item["status"] == "approved" }
      data["reserved"] = prior.filter_map { |item| item.dig("approval", "actions", "commission_cents") }.uniq
      clear = basis["party"].in?(%w[user platform]) && (basis["blocks"] - [ "refund" ]).empty?
      suggested = cap if clear && data["reserved"].empty?
      defaults["commission_cents"] = suggested
      raise Catalog::Error, "暂停结算时请留空保留金额" if pause && (input || pause != "1" || paid || !cap)
      actions["commission_cents"] = input ? cents(input) : (suggested unless pause)
      if input && (!cap || actions["commission_cents"] > cap)
        raise Catalog::Error, "请核实原应得佣金，保留总额不能超出原依据"
      end
      if input && data["reserved"].any? && data["reserved"] != [ actions["commission_cents"] ]
        raise Catalog::Error, "另有核准在途的保留总额，请核对后再办"
      end
      defaults["commission_action"] = commission_action(suggested, paid)
      actions["commission_action"] = commission_action(actions["commission_cents"], paid)
    end

    def commission_action(amount, paid)
      return "review" if amount.nil?
      paid ? "proposal" : "retain"
    end
  end
end
