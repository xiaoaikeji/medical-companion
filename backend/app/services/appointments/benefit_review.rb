module Appointments
  class BenefitReview
    INPUTS = %w[party return_points coupon_action].freeze

    def self.preview(admin, id, number:, decision: "approve", changes: {})
      locked(admin, id, number, decision) { |flow| flow.preview(changes) }
    end

    def self.decide!(admin, id, number:, ticket:, decision: "approve", changes: {}, note: nil)
      locked(admin, id, number, decision) { |flow| flow.decide!(ticket, changes, note) }
    end

    def self.locked(admin, id, number, decision)
      raise Catalog::Error, "请核对权益申请" unless number.is_a?(String) && decision.in?(%w[approve reject retry])
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        orders = scope.appointments.where(id: Directory.id(id))
        raise Patients::Denied unless orders.exists?
        with_order(orders, number) { |order| yield new(order, actor, number, decision) }
      end
    end

    def self.with_order(orders, number, &block) = BenefitRequest::Bindings.review(orders, number, &block)
    private_class_method :locked, :new, :with_order

    def request_class = BenefitRequest

    def initialize(order, actor, number, decision)
      @order, @actor, @decision = order, actor, decision
      @item = order.details.dig(request_class.key, "items")&.last
      expected = decision == "retry" ? "pending" : "requested"
      unless @item && @item["number"] == number && @item["status"] == expected && request_class.note(order, @item).present? &&
          (decision == "retry" ? @item["follow_up"].present? && @item["approval"] : !@item["approval"] && !@item["reviewed_at"])
        raise Catalog::Error, "申请或办理结果已变化，请核对原单记录"
      end
      identity = UserApp.lock("FOR SHARE").find_by(id: @item["identity_id"], user_id: order.user_id, status: "active")
      raise Patients::Denied unless identity && App.wechat_mini_programs.lock("FOR SHARE").find_by(
        provider: identity.provider, appid: identity.appid)&.accessible?
    end

    def preview(changes)
      unless changes.is_a?(Hash) && (changes.keys - INPUTS).empty? && changes.values.all? { |v| v.is_a?(String) } &&
          (@decision == "approve" || changes.empty?)
        raise Catalog::Error, "请核对本次权益处理方式"
      end
      edits = changes.compact_blank
      party = @item["responsibility"] || edits.fetch("party", "unknown")
      raise Catalog::Error, "请核对责任归属" unless Cancellation::PARTIES.key?(party)
      basis = { "party" => party, "version" => @order.lock_version, "order_no" => @order.order_no, "user_id" => @order.user_id }
      defaults = {}
      actions = BenefitPlan.new(@order, basis, defaults).plan(edits.except("party"))
      if @decision == "retry"
        actions = @item.fetch("approval").fetch("actions")
        basis.delete("blocked")
      end
      state = { "积分余额或批次" => basis.slice("points", "batches", "discarded", "held_returns"),
        "原券状态" => basis["coupon"], "原单及申请" => [ basis["version"], @item ], "核准方案" => [ party, defaults, actions ] }
      proof = [ @actor.id, @order.id, @item["number"], @decision, state.transform_values { |facts| Checkout.fingerprint(facts.to_json) } ]
      RefundReview::Quote.new(basis, { "actions" => defaults }, actions, verifier.generate(proof))
    end

    def decide!(ticket, changes, note)
      quote = preview(changes)
      verify_ticket!(quote, ticket)
      case @decision
      when "retry"
        action = "retried"
      when "reject"
        review!(quote, Change.note(note))
        @item["status"] = "rejected"
        action = "rejected"
      when "approve"
        approve!(quote, note)
        action = "approved"
      end
      BenefitRestoration.new(@order, @item).apply! unless @decision == "reject"
      BenefitRequest.save!(@order, @item, @actor, action)
      @item
    end

    private

    def verify_ticket!(quote, ticket)
      proof = verifier.verified(ticket) if ticket.is_a?(String)
      fresh = verifier.verified(quote.ticket)
      unless proof == fresh
        field = fresh.last.keys.find { |key| proof.last[key] != fresh.last[key] } if proof && proof.first(4) == fresh.first(4)
        raise Catalog::Error, "#{field || '原单或审核依据'}已变化，请核对最新试算再确认"
      end
    end

    def approve!(quote, note)
      raise Catalog::Error, quote.basis["blocked"] if quote.basis["blocked"]
      unless quote.actions["return_points"].to_i.positive? || quote.actions["coupon_action"].in?(%w[return reissue])
        raise Catalog::Error, "本次未选择可退权益，请核实或填写原因驳回"
      end
      adjusted = quote.actions != quote.suggestion["actions"]
      reason = adjusted || note.present? ? Change.note(note) : "按原单可退权益核准"
      review!(quote, reason)
      @item["approval"] = { "actions" => quote.actions, "adjusted" => adjusted, "method" => "manual" }
    end

    def verifier = Rails.application.message_verifier("appointment-benefit-review")

    def review!(quote, reason)
      sealed = RefundReview.note_cipher.encrypt_and_sign(reason, purpose: BenefitRequest.purpose(@order, @item, "review_note"))
      @item.merge!("reviewer_id" => @actor.id, "reviewed_at" => Time.current.iso8601(6), "review_note" => sealed,
        "responsibility" => quote.basis.fetch("party"), "review" => quote.suggestion.merge("basis" => quote.basis))
    end
  end
end
