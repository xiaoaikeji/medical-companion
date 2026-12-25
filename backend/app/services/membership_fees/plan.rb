module MembershipFees
  class Plan
    INTENTS = { "end" => "退会，结束本笔资格", "retain" => "只退差额，保留付费资格",
      "manual" => "退会，人工保留同级", "balance" => "只补退现金" }.freeze

    def self.verify_source!(order)
      app = order.app
      buyer = order.user
      error = "请核实原购买账号、支付凭证和会费到账"
      terms = order.data
      confirmation = MembershipEvent.where(user: buyer).find_by!(action: "confirm", number: order.number)
      unless order.fee_purchase? && app && confirmation.details.dig("input", "appid") == app.appid && app.appid == terms["appid"] && app.accessible? && buyer.status == "active" &&
          confirmation.details["before"] == terms["previous"] &&
          confirmation.details.dig("input", "offer") == terms.except("previous", "appid", "covered") &&
          order.cents == terms.fetch("due") && order.cents + terms.fetch("credit") == terms.fetch("price") &&
          order.paid == order.cents && order.state.in?(%w[active ended reconcile])
        raise Catalog::Error, error
      end
      identity = UserApp.for_app(app).lock("FOR SHARE").find_by!(id: order.fee.fetch("identity_id"), user: buyer, status: "active")
      if order.cents.zero?
        raise Catalog::Error, error unless terms["covered"] && order.payment_no.nil? && order.payment.empty? &&
          order.fee["applied_at"] && confirmation.qualification&.fetch("purchase") == order.number
        return
      end
      payment = order.payment
      settlement = MembershipEvent.where(user: buyer).find_by!(number: order.number, action: "settle")
      activation = settlement.qualification
      valid = if order.state == "reconcile"
        !activation && !order.fee["applied_at"]
      else
        activation && activation.values_at("source", "purchase", "level") == [ "paid", order.number, terms["target"] ]
      end
      raise Catalog::Error, error unless valid && settlement.details.dig("input", "outcome") == "paid" &&
        settlement.details.dig("input", "cents") == order.cents && (order.state == "reconcile" || order.fee["applied_at"]) &&
        order.payment_no&.match?(Payments::NUMBER) && payment["transaction_no"]&.match?(Payments::PROVIDER_NUMBER) &&
        payment.values_at("verified", "trade_state", "channel", "paid_cents", "identity_id", "payer_id", "app_id", "appid") ==
          [ true, "SUCCESS", "wechat", order.cents, identity.id, identity.openid, app.id, app.appid ] &&
        payment["version"].in?(%w[v2 v3]) && payment["config_ref"].present? && payment["mch_id"].present? &&
        !payment["issue"] && Time.iso8601(payment.fetch("paid_at")) == order.paid_at &&
        !Order.exists?(payment_no: order.payment_no) && !PassPurchase.exists?(payment_no: order.payment_no)
    rescue ActiveRecord::RecordNotFound, ArgumentError, KeyError, TypeError
      raise Catalog::Error, error
    end

    def initialize(order, account, item = nil)
      @order, @account, @item = order, account, item
    end

    def calculate(intent, requested, amount: nil, intake: false)
      self.class.verify_source!(@order)
      verify_history!
      others = @order.refund_items.excluding(@item)
      open = others.select { |r| r["status"].in?(Appointments::RefundBalance::OPEN) }
      reserved = open.sum { |r| r["amount_cents"].to_i }
      limit = @order.paid - @order.refunded - reserved
      covered = @order.paid.zero?
      active = @order.active_purchase?
      current = @account.current["purchase"] == @order.number
      raise Catalog::Error, "请先处理后续购买，再核对本单" if dependent?
      if covered
        raise Catalog::Error, "零差额只能撤销本笔资格" unless active && open.empty? && !amount && !requested && intent == "end"
      else
        raise Catalog::Error, "本单已无可退余额" unless limit.positive?
        raise Catalog::Error, "请核实申请金额" if requested && !(requested.is_a?(Integer) && requested.between?(1, 9_999_999_999))
      end
      suggestion = [ requested, limit ].compact.min unless covered
      amount ||= suggestion
      raise Catalog::Error, "拟退金额必须大于零且不能超过上限" if amount && !amount.between?(1, limit)
      options = active ? [ "end" ] : [ "balance" ]
      options << "retain" if active && !covered && @order.net > 1
      options << "manual" if active && !covered && current && !intake
      raise Catalog::Error, "请重新核对退会或只退差额" unless options.include?(intent)
      if intent == "retain" && amount >= @order.net
        blocked = "保留付费资格须剩余实付，退清请选择退会"
      end
      if others.any? { |r| r["issue"] || r["follow_up"].present? || r["status"].in?(%w[approved processing unknown]) }
        blocked = "前笔退款或资格处理未核清，请先核账"
      end
      previous = @order.data.fetch("previous")
      after = @account.current
      if current && intent.in?(%w[end manual])
        after = restoration(previous, intent)
      end
      left = @order.net - amount.to_i
      credit = after["source"] == "paid" ? credit_for(after["purchase"], left) : 0
      { "cash" => { "paid_cents" => @order.paid, "refunded_cents" => @order.refunded, "reserved_cents" => reserved,
          "ceiling_cents" => limit, "requested_cents" => requested, "suggested_cents" => suggestion },
        "order_no" => @order.number, "payment_no" => @order.payment_no, "user_id" => @order.user_id,
        "state" => @order.state, "credit" => @order.data.fetch("credit"), "mode" => @account.rules.mode,
        "current" => @account.current, "revision" => @account.revision, "previous" => previous, "after" => after,
        "before_credit" => @account.current["purchase"] ? credit_for(@account.current["purchase"], @order.net) : 0,
        "after_credit" => credit, "amount" => amount, "intent" => intent, "options" => options,
        "blocked" => blocked, "evidence" => evidence, "source" => Request.digest([ @order.fee, @order.data, @order.payment ]) }
    end

    def dependent?
      @account.records.where(kind: "purchase", state: %w[active paying created])
        .where("data#>>'{previous,purchase}' = ?", @order.number).exists?
    end

    def verify_history!
      rows = @order.refund_items
      receipts = @order.refunds.index_by(&:number)
      ok = rows.all? do |r|
        next false unless r["applicant_id"] == @order.user_id && r["payment_no"] == @order.payment_no &&
          r["transaction_no"] == @order.payment["transaction_no"]
        next r["kind"] == "fee_exit" && !r["amount_cents"] if @order.cents.zero?
        child = receipts.delete(r["refund_no"])
        state = { "requested" => "pending", "processing" => "approved", "succeeded" => "success" }.fetch(r["status"], r["status"])
        r["kind"] == "fee" && child && child.cents.positive? && child.cents == r["amount_cents"] && child.state == state &&
          child.user_id == @order.user_id
      end
      expected = rows.select { |r| r["status"] == "succeeded" && r["kind"] == "fee" }.sum { |r| r["amount_cents"] }
      unless ok && receipts.empty? && rows.pluck("refund_no").uniq.size == rows.size && expected == @order.refunded &&
          @order.net == @order.paid - @order.refunded && @order.available >= 0
        raise Catalog::Error, "会费退款记录与原单不一致，请核实"
      end
    end

    private

    def credit_for(number, remaining)
      source = @account.records.fees.find_by!(number: number)
      raise Catalog::Error, "请核实当前付费依据" unless source.active_purchase?
      self.class.verify_source!(source) unless source == @order
      source.data.fetch("credit") + (source == @order ? remaining : source.net)
    end

    def restoration(previous, intent)
      return { "level" => @account.current["level"], "purchase" => nil, "source" => "manual" } if intent == "manual"
      if previous["purchase"]
        source = @account.records.fees.find_by(number: previous["purchase"])
        raise Catalog::Error, "请核实原付费资格" unless source&.active_purchase? && source.data["target"] == previous["level"]
        self.class.verify_source!(source)
      end
      eligible = @account.rules.eligible(@account.progress)
      return previous if eligible["rank"] <= @account.rules.level(previous["level"])["rank"]
      { "level" => eligible["code"], "purchase" => nil, "source" => "auto" }
    end

    def evidence
      ids = @account.events.where("qualification->>'purchase' = ?", @order.number).ids
      result = { "discount" => 0, "confirmed" => [], "pending" => [], "partial" => [], "missing" => [] }
      return result if ids.empty?
      orders = Order.appointments.where(user_id: @order.user_id).where("checkout->>'choice' = 'member'").index_by(&:order_no)
      records = @account.records.where(kind: "service").index_by(&:number)
      (orders.keys | records.keys).sort.each do |number|
        order = orders[number]
        snapshot = records[number]&.data&.dig("snapshot")
        member = order&.checkout&.dig("member") || snapshot
        next unless ids.include?(member&.dig("acquisition"))
        next if order&.status == "cancelled" || (order&.paid.to_i.positive? && order.refunded == order.paid)
        if !order || order.checkout["choice"] != "member" || member["level"] != @order.data["target"] ||
            member["discount"] != order.checkout["discount"] || (snapshot && member != snapshot) ||
            (order.completed_at && !snapshot && order.paid.to_i.positive?)
          result["missing"] << number
        elsif !order.completed_at || order.refund_status == "processing" || order.payment_review?
          result["pending"] << number
        elsif order.refunded.positive?
          result["partial"] << [ number, member["discount"], order.refunded ]
        elsif member["discount"].to_i.positive?
          result["confirmed"] << number
          result["discount"] += member["discount"]
        end
      end
      result
    end
  end
end
