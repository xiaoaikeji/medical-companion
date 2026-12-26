module PassSales
  class Review < Appointments::BenefitReview
    INPUTS = %w[amount card_action party return_points coupon_action revoke_points level].freeze
    PARTIES = Appointments::Cancellation::PARTIES.slice("user", "platform").freeze

    def self.inputs(order)
      INPUTS + order.snapshot.fetch("groups").keys.each_index.map { |i| "units_#{i}" }
    end

    def self.authorize!(order, admin)
      actor = Marketing.authorize!("plan", admin, :refund, [ order.user_id, order.pass_card.holder_id ])
      PeizhenPlans.check_order_access!(order, actor)
      actor
    end

    def self.locked(admin, id, number, decision)
      raise Patients::Denied unless admin.is_a?(Admin) && admin.persisted? && decision.in?(%w[approve reject retry reapply])
      PassPurchase.transaction(requires_new: true) do
        actor = Marketing.authorize!("plan", admin, :refund)
        PassRefundBindings.review(PassPurchase.where(id: Directory.id(id)), number, reviewer: actor) do |row|
          authorize!(row, actor)
          item = row.refund_items.find { |r| r["refund_no"] == number }
          eligible = case decision
          when "retry" then item && item["status"] == "succeeded" && item["follow_up"].present? && !item["issue"]
          when "reapply" then item && Request.reapplicable?(row, item)
          else item && item["status"] == "requested" && !item["approval"] && !item["attempted"]
          end
          unless eligible
            raise Catalog::Error, "申请已办理或已变化，请核对最新记录"
          end
          yield new(row, actor, item, decision)
        end
      end
    end
    private_class_method :locked

    def self.automatic!(row, item)
      flow = new(row, nil, item, "approve")
      quote = flow.preview("party" => "user")
      return unless flow.automatic?(quote)
      flow.decide!(quote.ticket, { "party" => "user" }, nil)
    end

    def self.verify_approval!(row, item)
      actor = authorize!(row, Admin.find(item.fetch("reviewer_id"))) if item["decision"] == "manual"
      flow = new(row, actor, item, "approve")
      quote = flow.preview(item.fetch("changes"))
      plan = item.fetch("approval").fetch("actions")
      basis = item.fetch("review")
      unless !quote.basis["blocked"] && (actor || (item["decision"] == "auto_unused" && flow.automatic?(quote))) &&
          item["responsibility"] == quote.basis["party"] && item["decision"] == item["approval"]["method"] &&
          quote.actions == plan && plan["amount_cents"] == item["amount_cents"] &&
          unchanged?(basis, quote.basis) &&
          basis.fetch("cash").except("reserved_cents", "ceiling_cents") == quote.basis.fetch("cash").except("reserved_cents", "ceiling_cents") &&
          basis.fetch("card").slice("holder", "action", "counts") == quote.basis.fetch("card").slice("holder", "action", "counts") &&
          basis.dig("card", "action") == item["card_action"] && Request.note(row, item, "review_note").present?
        raise Catalog::Error, "原购卡款、卡组或关联权益已变化，请重新核实"
      end
    rescue ActiveRecord::RecordNotFound, Marketing::Error, Memberships::Error, KeyError
      raise Catalog::Error, "请重新核实审核权限和原卡依据"
    end

    # A later application may reserve the remainder. The current payment
    # must still fit, and no action, qualification or source may change.
    def self.unchanged?(before, after)
      return false unless before.except("card", "cash", "level") == after.except("card", "cash", "level")
      fields = %w[before revision booked code suggested metric threshold uncertain source options]
      before["level"]&.slice(*fields) == after["level"]&.slice(*fields)
    end

    def initialize(order, actor, item, decision)
      @order, @actor, @item, @decision = order, actor, item, decision
      identity = UserApp.lock("FOR SHARE").find_by(id: item["identity_id"], user_id: order.user_id, status: "active")
      app = identity && App.wechat_mini_programs.lock("FOR SHARE").find_by(provider: identity.provider, appid: identity.appid)
      raise Patients::Denied unless app&.accessible? && Request.note(order, item).present? &&
        item["applicant_id"] == order.user_id && item["payment_no"] == order.payment_no
    end

    def automatic?(quote)
      level = quote.basis["level"]
      quote.basis["clearance"].present? && !quote.basis["blocked"] && level && level["booked"] && !level["uncertain"] &&
        level["source"].in?(%w[basic auto]) && level["code"] == quote.actions["level"] && quote.actions["amount_cents"] == @order.paid
    end

    def preview(changes)
      unless changes.is_a?(Hash) && (changes.keys - self.class.inputs(@order)).empty? && changes.values.all? { |v| v.is_a?(String) } &&
          (@decision == "approve" || changes.empty?)
        raise Catalog::Error, "请核对本次购卡售后选项"
      end
      edits = changes.compact_blank
      input = @item.fetch("input")
      cash = @order.paid.positive?
      party = edits.fetch("party", "unknown")
      raise Catalog::Error, "请核对责任归属" unless party == "unknown" || PARTIES.key?(party)
      if edits["amount"]
        raise Catalog::Error, "请按元填写正数，最多两位小数" unless cash && edits["amount"].match?(/\A\d{1,12}(?:\.\d{1,2})?\z/)
        amount = (BigDecimal(edits["amount"]) * 100).to_i
      end
      plan = Plan.new(@order, @item)
      if @decision == "approve"
        action = edits.fetch("card_action", input.fetch("action"))
        counts = selection(action, changes, input)
        basis = plan.quote(action, counts, input["requested_cents"], amount: amount)
        basis["selection"] = { "action" => action, "counts" => counts }
        basis["applicant"] = digest(@item.slice("reason", "applicant_id", "identity_id", "requested_at", "input"))
        amount ||= basis.dig("cash", "suggested_cents")
        if amount && amount + @order.refunded == @order.paid && @order.state == "paid" && basis.dig("card", "action") != "void"
          basis.merge!(plan.quote(action, counts, input["requested_cents"], amount: amount))
        end
        basis["adjusted_shares"] = basis["selection"] != input.slice("action", "counts") || basis.dig("card", "action") != action
        if amount && !amount.between?(1, basis.dig("cash", "ceiling_cents"))
          raise Catalog::Error, "拟退金额须大于零且不超过 #{Yuan.format(basis.dig("cash", "ceiling_cents"))}"
        end
        basis.merge!("order_no" => @order.number, "payment_no" => @order.payment_no, "user_id" => @order.user_id,
          "refund_no" => @item["refund_no"], "party" => party)
        basis["clearance"] = Request.automatic_evidence(@order, @item, basis) unless @actor
        defaults = { "amount_cents" => basis.dig("cash", "suggested_cents") }
        actions = Benefits.new(@order, basis, defaults).project(edits, amount)
        Memberships.authorize!(@actor, :review, @order.user) if @actor && basis.dig("level", "booked")
        basis["blocked"] = "请先核实前笔退款和权益结果，再重新试算" if basis["uncertain"]
      else
        plan.verify!
        basis = @item.dig("suggestion", "basis")
        defaults = actions = {}
      end
      proof = [ @actor&.id, @order.id, @item["refund_no"], @decision,
        { "原单及申请" => digest([ @order.lock_version, @item ]), "卡组和金额" => digest(basis.slice("card", "cash")),
          "会员进度" => digest(basis["level"]), "核准方案或权益" => digest([ basis, actions, defaults ]) } ]
      Appointments::RefundReview::Quote.new(basis, { "actions" => defaults }, actions, verifier.generate(proof))
    end

    def decide!(ticket, changes, note)
      quote = preview(changes)
      verify_ticket!(quote, ticket)
      if @decision == "reapply"
        return Request.reapply!(@order, @item, @actor, Appointments::Change.note(note))
      elsif @decision == "retry"
        Restoration.new(@order, @item).apply!
      else
        approve = @decision == "approve"
        raise Catalog::Error, quote.basis["blocked"] if quote.basis["blocked"]
        if approve
          raise Catalog::Error, "请核实并选择责任归属" unless PARTIES.key?(quote.basis["party"])
          raise Catalog::Error, "请填拟退金额" if @order.paid.positive? && !quote.actions["amount_cents"]
          if @order.paid.zero? && !quote.actions["return_points"].to_i.positive? && !quote.actions["coupon_action"].in?(%w[return reissue])
            raise Catalog::Error, "请核实可退权益"
          end
        end
        adjusted = quote.basis["adjusted_shares"] || quote.actions != quote.suggestion["actions"]
        reason = (!approve || adjusted || note.present?) ? Appointments::Change.note(note) : "按购卡原单及建议方案办理"
        stamp = Time.current.iso8601(6)
        @item.merge!("review" => quote.basis, "reviewer_id" => @actor&.id, "reviewed_at" => stamp,
          "review_note" => Request.seal(@order, @item, reason, "review_note"))
        if approve
          Plan.lock_shares!(@order, @item, quote.basis.fetch("card"))
          method = @actor ? "manual" : "auto_unused"
          @item.merge!("decision" => method, "changes" => changes, "status" => "approved", "responsibility" => quote.basis["party"],
            "approval" => { "actions" => quote.actions, "approved_at" => stamp, "method" => method, "adjusted" => adjusted })
          if @order.paid.positive?
            @item["amount_cents"] = quote.actions.fetch("amount_cents")
          else
            @item.merge!("status" => "succeeded", "verified_at" => stamp)
            Receipt.finish!(@order, @item)
          end
        else
          @item["status"] = "rejected"
          Receipt.finish!(@order, @item)
        end
      end
      Request.save!(@order, @item, @actor, @decision)
      @item
    end

    private

    def selection(action, changes, input)
      keys = @order.snapshot.fetch("groups").keys.sort
      keys.each_with_index.each_with_object({}) do |(key, i), counts|
        value = changes.fetch("units_#{i}", input["counts"].fetch(key, 0).to_s)
        next if value.blank? || value == "0" || action != "revoke_groups"
        raise Catalog::Error, "请核实每组退回次数" unless value.match?(/\A[1-9]\d{0,8}\z/)
        counts[key] = value.to_i
      end
    end

    def verifier = Rails.application.message_verifier("pass-purchase-review")
    def digest(value) = Appointments::Checkout.fingerprint(value.to_json)
  end
end
