module Appointments
  # A signed selection is never a price source. Both intake and coordination
  # pass only freshly calculated terms while holding the account and calendar.
  class Checkout
    def initialize(quote, at, person_id)
      @quote = quote
      @at, @person_id = at, person_id
    end

    def self.fingerprint(ticket) = Digest::SHA256.hexdigest(ticket)

    def attributes(details, duration)
      now = Time.current.floor(6)
      terms = @quote.terms
      cash = terms.fetch("payable").positive?
      deadline = now + terms.fetch("payment_minutes").minutes if cash
      assignment = details.fetch("assignment")
      if cash && @at && @person_id
        assignment["hold"] = { "status" => "held", "start_at" => @at.iso8601,
          "end_at" => (@at + duration.minutes).iso8601 }
      end
      discounts = []
      if terms.fetch("discount").positive?
        discounts << { "kind" => terms.fetch("choice"), "amount_cents" => terms.fetch("discount") }
      end
      discounts << { "kind" => "points", "amount_cents" => terms["offset"] } if terms.fetch("offset").positive?
      snapshot = terms.merge("confirmed_at" => now.iso8601(6), "discounts" => discounts,
        "fingerprint" => self.class.fingerprint(@quote.ticket))
      { details: details, scheduled_at: @at, expires_at: deadline, priced: true, payable: terms.fetch("payable"),
        checkout: snapshot, status: cash ? "pending_payment" : "pending_settlement" }
    end

    def reserve!(order)
      terms = order.checkout
      if terms["choice"] == "card"
        Marketing::Passes.hold!(card: PassCard.find(terms.fetch("card_id")), user: order.user, number: order.order_no,
          bucket: terms.fetch("bucket"), item: terms.fetch("item"), slot: { at: @at, area_id: order.area_id,
            hospital_id: order.hospital_id, address: order.details["address"], manual_hospital: order.details["hospital_name"],
            selected_skill_ids: order.snapshot.fetch("selected_skill_ids") })
      else
        reserve_payment!(order, terms)
      end
      if @at && @at < Time.current + order.service.rules.fetch("advance_booking", 0).minutes
        raise Pricing::Changed, "已超过可预约时间，请重新选择"
      end
    end

    private

    def reserve_payment!(order, terms)
      if (id = terms["coupon_id"])
        coupon = Coupon.find(id)
        Marketing::Coupons.hold!(coupon: coupon, user: order.user, number: order.order_no,
          lines: [ { item: terms.fetch("item"), cents: terms.fetch("price") } ])
      end
      result = terms.dup
      if terms.fetch("points").positive?
        hold = Points::Ledger.new(order.user).hold!(key: "co.#{order.order_no}", source: "checkout", number: order.order_no,
          app: order.app, order_id: order.id, amount: terms["points"], deadline: order.expires_at)
        raise Pricing::Changed, "积分批次已变化，请重新确认" unless hold.allocation.stringify_keys == terms["allocations"]
        result["hold_id"] = hold.id
      end
      result["payment_deadline"] = order.expires_at.iso8601(6) if order.expires_at
      # The enclosing order transaction already owns the authenticated buyer.
      # This is the same event consumed by the existing checkout ledger.
      MarketingEvent.create!(kind: "checkout", action: "confirm", number: order.order_no, app: order.app, user: order.user,
        facts: { "order_id" => order.id }, result: result)
    end
  end
end
