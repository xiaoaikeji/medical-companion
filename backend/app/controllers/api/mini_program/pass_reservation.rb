module Api
  module MiniProgram
    # Under the buyer + purchase locks, match the original reservation and
    # still-held assets. A new catalogue price cannot replace this snapshot.
    class PassReservation
      Unavailable = PassOffersController::Unavailable

      def self.verify!(order, identity, event: nil)
        terms = order.snapshot
        deadline = Time.iso8601(terms.fetch("payment_deadline"))
        raise Unavailable unless order.state == "reserved" && order.user_id == identity.user_id && order.app_id == identity.app.id &&
          order.paid.nil? && order.paid_at.nil? && order.refunded.zero? && order.refund_status == "none" &&
          !order.pass_card && deadline.future? && deadline > order.created_at && order.payable.is_a?(Integer) &&
          order.payable.between?(1, AccountPagination::MAX_SAFE_INTEGER)
        scope = order.marketing_events.where(kind: "plan", user_id: order.user_id, app_id: order.app_id)
        purchase = scope.find_by(action: "purchase")
        if event || purchase
          raise Unavailable unless purchase && (!event || purchase == event) && !purchase.actor_id &&
            purchase.result == { "identity_id" => identity.id, "snapshot" => Appointments::Checkout.fingerprint(terms.to_json) }
        end
        reserve = scope.find_by(action: "reserve", number: order.number)
        raise Unavailable unless reserve && reserve.facts["deadline"] == deadline.as_json &&
          reserve.facts["expected"].eql?(terms.except("hold_id", "payment_deadline")) &&
          reserve.facts.values_at("offer", "version", "coupon").eql?([ order.marketing_offer_id, terms["version"], terms["coupon_id"] ]) &&
          terms["price"] - terms.fetch("discount", 0) - terms.fetch("offset", 0) == order.payable
        if terms["coupon_id"]
          coupon = Coupon.lock.find_by(id: terms["coupon_id"], user_id: order.user_id, state: "held", order_number: order.number)
          held = coupon&.marketing_events&.find_by(kind: "coupon", action: "hold", user_id: order.user_id, number: order.number)
          raise Unavailable unless held && held.facts == { "id" => coupon.id, "lines" => [ { "plan" => order.marketing_offer_id, "cents" => terms["price"] } ] }
        end
        if terms.fetch("points", 0).positive?
          hold = PointOperation.find_by(id: terms.fetch("hold_id"), user_id: order.user_id, appid: identity.appid,
            kind: "hold", source: "pass", operation_key: "card.#{order.number}", number: order.number, deadline: deadline, amount: terms["points"])
          raise Unavailable unless hold && Points::Book.read(order.user).holds.key?(hold.id)
        else
          raise Unavailable if terms.key?("hold_id")
        end
        deadline
      end
    end
  end
end
