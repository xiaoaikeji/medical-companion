module Appointments
  # Isolate business conflicts by benefit. Unexpected failures, including an
  # audit failure, must roll back the receipt so a query can replay it.
  class RefundRestoration
    LABELS = { "points" => "积分批次或可退份额已变化", "coupon" => "原券状态或补券依据已变化",
      "checkout" => "原单营销结清记录待核实", "grant" => "原赠分批次、扣回或豁免份额已变化",
      "progress" => "会员进度与原服务记录不一致", "level" => "会员资格已变化，保留现级待复核",
      "commission" => "佣金收款人、金额或结算状态已变化" }.freeze

    def initialize(order, item)
      @order, @item = order, item
      @basis = item.dig("suggestion", "basis")
      @plan = item.dig("approval", "actions")
      @user = order.user
    end

    def apply!
      unless @item["channel_state"] == "SUCCESS" && @item["status"] == "succeeded" && @item["verified_at"] &&
          @item["attempted"] && @item["channel_refund_no"] && @item == @order.cancellation_request &&
          @basis["user_id"] == @user.id && @basis["order_no"] == @order.order_no &&
          @basis["payment_no"] == @order.payment_no && @item.slice(*@plan.keys) == @plan
        raise Payments::InvalidResult
      end
      apply_redemption!
    end

    private

    def apply_redemption!
      @item["applied"] ||= {}
      @item["follow_up"] ||= {}
      restore("points") { points! } if @plan["return_points"].to_i.positive?
      restore("coupon") { coupon! } if @plan["coupon_action"].in?(%w[return reissue])
    end

    def restore(key)
      return if @item["applied"].key?(key)
      record = Order.transaction(requires_new: true) do
        verify_source!
        yield
      end
      @item["applied"][key] = record.merge("at" => Time.current.iso8601(6))
      @item["follow_up"].delete(key)
    rescue Marketing::Error, Points::Error, ActiveRecord::RecordNotFound, Memberships::Error
      @item["follow_up"][key] = LABELS.fetch(key)
    end

    def verify_source!
      raise Marketing::Pending unless @order.paid == @order.refunded &&
        @order.cancellation["party"] == @item["responsibility"] && !@order.fulfillment["started_at"]
    end

    def return_number = @item["refund_no"]
    def return_remark = @item["kind"] == "service" ? "服务售后退款" : "取消预约退款"

    def original_spend(facts)
      original = PointOperation.find_by!(id: facts["spend_id"], user: @user, order_id: @order.id,
        kind: "spend", source: "checkout", number: @order.order_no)
      raise Points::Mismatch unless original.allocation == @order.checkout["allocations"] && original.amount == facts["spent"]
      original
    end

    def points!
      facts = @basis.fetch("points")
      original = original_spend(facts)
      if facts["expired_point_days"]
        setting = Setting.lock("FOR SHARE").find_by(key: "marketing")
        raise Points::Mismatch unless (setting&.settings&.fetch("expired_point_days", 7) || 7) == facts["expired_point_days"]
      end
      ledger = Points::Ledger.new(@user)
      op = ledger.return!(key: "checkout.return.#{return_number}", spend: original, number: return_number,
        amount: @plan["return_points"], responsibility: @item["responsibility"].to_sym, remark: return_remark)
      credits = op.entries.to_h { |entry| [ entry.source_id.to_s, entry.points ] }
      raise Points::Mismatch unless credits == @plan["credits"] && op.discarded == @plan["discarded"] &&
        op.extensions.keys.sort == @plan["extension_roots"].sort
      { "operation_id" => op.id, "credited" => credits.values.sum }
    end

    def coupon!
      facts = @basis.fetch("coupon")
      coupon = Coupon.lock.find_by!(id: @order.checkout["coupon_id"], user: @user, order_number: @order.order_no, state: "used")
      Setting.lock("FOR SHARE").find_by(key: "marketing")
      reissue = @plan["coupon_action"] == "reissue"
      raise Marketing::Pending unless coupon.id == facts["id"] && coupon.expires_at.iso8601(6) == facts["expires_at"] &&
        !Coupon.exists?(replacement_for: coupon) && !coupon.marketing_events.exists?(number: @order.order_no, action: "return") &&
        (reissue ? PeizhenCoupons.reissue_days == facts["reissue_days"] : coupon.expires_at > Time.current)
      event = Marketing::Coupons.return!(coupon: coupon, user: @user, number: @order.order_no,
        refund: return_number, responsibility: @item["responsibility"].to_sym, reissue: reissue)
      if reissue
        @item["replacement_coupon_id"] = Coupon.find_by!(replacement_for: coupon, user: @user).id
      else
        raise Marketing::Pending unless coupon.reload.status == "available"
      end
      { "event_id" => event.id, "action" => @plan["coupon_action"] }
    end
  end
end
