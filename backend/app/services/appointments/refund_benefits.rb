module Appointments
  # A read-only projection of the original checkout. The spend and coupon
  # stay consumed until a verified successful refund is applied separately.
  class RefundBenefits
    class ResponsibilityRequired < Catalog::Error; end

    def initialize(order, basis, defaults)
      @order, @basis, @defaults = order, basis, defaults
      @terms = order.checkout
      @party = basis["party"].to_sym
      @events = MarketingEvent.where(user_id: order.user_id, number: order.order_no)
    end

    def plan(changes)
      unless changes.is_a?(Hash) && changes.keys.all? { |k| k.in?(%w[return_points coupon_action]) }
        raise Catalog::Error, "本单须退清剩余实付，不能调整现金或驳回"
      end
      check_unperformed!
      checkout_plan(changes)
    end

    private

    def checkout_plan(changes)
      @settings = Setting.lock("FOR SHARE").find_by(key: "marketing")&.settings || {}
      @plan = @defaults.dup
      points!(changes["return_points"]) if @terms["points"].to_i.positive?
      coupon!(changes["coupon_action"]) if @terms["coupon_id"]
      raise Catalog::Error, "请核实本单实际抵扣的权益" unless (changes.keys - @defaults.keys).empty?
      @plan
    rescue Points::Pending
      raise ResponsibilityRequired, "原抵扣积分已过期，请先核实取消责任和补用期限"
    rescue Points::Error, Marketing::Error, KeyError, TypeError, ActiveRecord::RecordNotFound, ActiveRecord::SoleRecordExceeded
      raise Catalog::Error, "请核实原单的积分批次、用券记录和已退份额"
    end

    def check_unperformed!
      if @events.exists?(kind: "checkout", action: "complete") || MembershipRecord.exists?(number: @order.order_no) ||
          PointOperation.exists?(user_id: @order.user_id, number: @order.order_no, kind: "grant") ||
          @order.details["commission"].present? || @order.fulfillment["commission"].present?
        raise Catalog::Error, "发现履约、赠分或结算记录，请先核实"
      end
      if @terms["choice"] == "member"
        @basis["membership"] = @terms.fetch("member").slice("level", "discount", "version")
        @defaults["membership_action"] = "unchanged"
      end
    end

    def original_spend(book)
      event = @events.find_by!(kind: "checkout", action: "settle")
      spend = book.operations.fetch(event.result.fetch("operation"))
      unless spend.kind == "spend" && spend.source == "checkout" && spend.number == @order.order_no &&
          spend.order_id == @order.id && spend.allocation == @terms["allocations"] && spend.amount == @terms["points"]
        raise Points::Mismatch
      end
      spend
    end

    def points!(input)
      raise Points::Mismatch unless Points.policy == PeizhenPoints
      book = Points::Book.read(@order.user)
      spend = original_spend(book)
      maximum = spend.entries.sum { |entry| -entry.points - book.returned[entry.id] }
      previous = @order.refund_items.select { |item| item["status"] == "succeeded" }
      claimed = previous.sum { |item| item.fetch("return_points", 0) }
      raise Points::Mismatch unless claimed.is_a?(Integer) && claimed.between?(0, spend.amount - maximum)
      maximum -= held_returns(book, spend)
      raise Points::Mismatch if maximum.negative?
      unless input.nil? || (input.is_a?(String) && input.match?(/\A\d{1,10}\z/) && input.to_i <= maximum)
        raise Catalog::Error, "返还积分应为 0 到 #{maximum} 之间的整数"
      end
      @basis["points"] = { "spend_id" => spend.id, "spent" => spend.amount, "remaining" => maximum,
        "available" => book.available, "balance" => book.net, "revision" => book.operations.keys.last }
      if spend.entries.any? { |entry| book.batches.fetch(entry.source_id).expired?(book.now) }
        @basis["points"]["expired_point_days"] = @settings.fetch("expired_point_days", 7)
      end
      @defaults.merge!(allocation(book, spend, full_return? ? maximum : 0))
      @plan.merge!(allocation(book, spend, input ? input.to_i : @defaults.fetch("return_points")))
    end

    def full_return? = true
    def held_returns(_book, _spend) = 0
    def held_coupon? = false

    def allocation(book, spend, amount)
      credits, skipped, extensions = book.return_plan(spend, amount, @party)
      returned = credits.values.sum(&:first)
      { "return_points" => amount, "credits" => credits.transform_values(&:first), "discarded" => skipped,
        "extension_roots" => extensions.keys, "credited_points" => returned,
        "expected_points" => Points::Book.available(book.net + returned, book.held, 0) }.deep_stringify_keys
    end

    def expired_coupon!
      raise ResponsibilityRequired, "原券已过期，请先核实取消责任再试算补券"
    end

    def coupon!(input)
      row = Coupon.lock.find_by!(id: @terms["coupon_id"], user_id: @order.user_id)
      raise Marketing::Pending unless @events.exists?(coupon: row, kind: "coupon", action: "settle") &&
        @events.exists?(coupon: row, kind: "coupon", action: "hold")
      used = @events.exists?(coupon: row, kind: "coupon", action: "return") || Coupon.exists?(replacement_for_id: row.id)
      prior = @order.refund_items.any? { |item| item["status"] == "succeeded" && item["coupon_action"].in?(%w[reissue return]) }
      raise Marketing::Pending if prior && !used
      raise Marketing::Pending unless used || (row.state == "used" && row.order_number == @order.order_no)
      expired = row.expires_at <= Time.current
      held = held_coupon?
      if expired && !used && !held && full_return? && @party == :unknown
        expired_coupon!
      end
      available = [ "none" ]
      available << "return" unless expired || used || held
      available << "reissue" unless used || held
      suggested = if used || held || !full_return?
        "none"
      elsif expired
        @party == :platform ? "reissue" : "none"
      else
        "return"
      end
      raise Catalog::Error, "请核实原券是否已处理或过期" unless input.nil? || available.include?(input)
      days = PeizhenCoupons.reissue_days
      raise Marketing::Pending unless days.is_a?(Integer) && days.positive?
      @basis["coupon"] = { "id" => row.id, "name" => row.snapshot["name"], "discount" => @terms["discount"],
        "expired" => expired, "expires_at" => row.expires_at.iso8601(6), "handled" => used, "options" => available,
        "reissue_days" => days }
      @basis["coupon"]["reserved"] = true if held
      @defaults["coupon_action"] = suggested
      @plan["coupon_action"] = input || suggested
    end
  end
end
