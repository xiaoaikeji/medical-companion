module Api
  module MiniProgram
    # A replay checks the immutable purchase and actual debits, not today's
    # offer, remaining inventory or whether a coupon can be spent again.
    class PassCoverReceipt
      Unavailable = PassOffersController::Unavailable
      LIMIT = AccountPagination::MAX_SAFE_INTEGER

      def initialize(buyer, app, offer_id, version, coupon_id, use_points)
        @buyer, @app, @offer_id, @version, @coupon_id, @use_points = buyer, app, offer_id, version, coupon_id, use_points
      end

      def verify!(event)
        @order = PassPurchase.lock.find_by(id: event.pass_purchase_id, user: @buyer, app: @app, marketing_offer_id: @offer_id)
        raise Unavailable unless @order && @order.state == "paid" && @order.paid.eql?(0) && @order.payment == {} &&
          @order.payment_no.nil? && @order.refund == {} && @order.refund_status == "none" && @order.refunded.eql?(0) &&
          @order.paid_at&.between?(@order.created_at, Time.current) && @order.lock_version.between?(1, LIMIT) &&
          @order.number.is_a?(String) && BusinessNumber::FORMAT.match?(@order.number)
        @number = @order.number
        @card = PassCard.lock.find_by(id: event.pass_card_id, pass_purchase: @order, holder: @buyer)
        raise Unavailable unless @card && [ @order.id, @card.id ].all? { |id| id.between?(1, LIMIT) }
        @terms = @order.snapshot
        raise Unavailable unless @terms.is_a?(Hash) && event.result == { "snapshot" => Appointments::Checkout.fingerprint(@terms.to_json) }
        verify_terms!
        PassSales::Plan.new(@order).verify!
        verify_coupon! if @coupon_id
        verify_points!
        { id: @order.id, number: @number, offer_id: @offer_id, card_id: @card.id, version: @order.lock_version,
          status: "covered", due_cents: 0, paid_cents: 0, covered_at: @order.paid_at.utc.iso8601(3) }
      end

      private

      def verify_terms!
        price = @terms.fetch("price")
        discount, offset = @terms.fetch("discount", 0), @terms.fetch("offset", 0)
        @points = @terms.fetch("points", 0)
        raise Unavailable unless @terms["due"].eql?(0) && @terms["version"].eql?(@version) && @terms["coupon_id"].eql?(@coupon_id) &&
          [ price, discount, offset, @points ].all? { |n| n.is_a?(Integer) && n.between?(0, LIMIT) } && price.positive? &&
          price == discount + offset && discount.positive? == !!@coupon_id && offset.positive? == @points.positive?
        if @points.positive?
          raise Unavailable unless @use_points && @terms["redeem"] == true && @terms["payment_deadline"].is_a?(String)
          @deadline = Time.iso8601(@terms["payment_deadline"])
          raise Unavailable unless @deadline >= @order.paid_at
        elsif @terms.key?("hold_id") || @terms.key?("payment_deadline")
          raise Unavailable
        end
        reserve = @order.marketing_events.find_by(kind: "plan", action: "reserve", app: @app, user: @buyer, number: @number)
        expected = { "offer" => @offer_id, "version" => @version, "coupon" => @coupon_id, "use_points" => @use_points,
          "expected" => @terms.except("payment_deadline", "hold_id"), "deadline" => @deadline&.as_json }
        raise Unavailable unless reserve && reserve.facts.eql?(expected)
        @settle = @order.marketing_events.find_by(kind: "plan", action: "settle", user: @buyer, number: @number, pass_card: @card)
        paid = { "id" => @order.id, "outcome" => "paid", "cents" => 0, "paid_at" => @order.paid_at.utc.as_json }
        raise Unavailable unless @settle && @settle.facts.eql?(paid)
      end

      def verify_coupon!
        coupon = Coupon.lock.find_by(id: @coupon_id, user: @buyer, state: "used", order_number: @number)
        raise Unavailable unless coupon && coupon.starts_at <= @order.paid_at && coupon.expires_at > @order.paid_at &&
          coupon.snapshot.is_a?(Hash) && coupon.snapshot["scope"] == "plans" && coupon.snapshot["plans"].is_a?(Array) &&
          coupon.snapshot["plans"].include?(@offer_id) && (@points.zero? || coupon.snapshot["points"] == true)
        minimum, discount = coupon.snapshot.values_at("minimum", "discount")
        price = @terms.fetch("price")
        raise Unavailable unless minimum.is_a?(Integer) && minimum.between?(0, price) && discount.is_a?(Integer) &&
          [ discount, price ].min == @terms.fetch("discount")
        events = coupon.marketing_events.where(kind: "coupon", number: @number, user: @buyer)
        held = { "id" => @coupon_id, "lines" => [ { "plan" => @offer_id, "cents" => @terms["price"] } ] }
        used = { "id" => @coupon_id, "outcome" => "paid" }
        raise Unavailable unless events.find_by(action: "hold")&.facts.eql?(held) && events.find_by(action: "settle")&.facts.eql?(used)
      end

      def verify_points!
        if @points.zero?
          raise Unavailable unless @settle.result == {}
          return
        end

        spend_id = @settle.result.fetch("spend")
        hold_id = @terms.fetch("hold_id")
        raise Unavailable unless @settle.result.keys == [ "spend" ] && [ spend_id, hold_id ].all? { |n| n.is_a?(Integer) && n.positive? }
        scope = PointOperation.where(user: @buyer, appid: @app.appid, source: "pass", number: @number, amount: @points, order_id: nil)
        hold = scope.find_by(id: hold_id, kind: "hold", operation_key: "card.#{@number}", deadline: @deadline)
        spend = scope.find_by(id: spend_id, kind: "spend", operation_key: "card.settle.#{@order.id}", reference_id: hold_id, paid_at: @order.paid_at)
        raise Unavailable unless hold && spend && hold.allocation.eql?(spend.allocation) &&
          spend.entries.sum(:points) == -@points && !Points::Book.read(@buyer).holds.key?(hold.id)
      end
    end
  end
end
