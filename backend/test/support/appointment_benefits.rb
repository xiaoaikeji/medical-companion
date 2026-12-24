module AppointmentBenefits
  def pass_card(holder: @buyer, deadline: @at + 1.day)
    group = { title: "门诊陪同", items: [ @service.code ], units: 1, durations: { @service.code => @service.duration } }
    offer = MarketingOffer.create!(name: "门诊关怀卡", kind: "plan", enabled: true, terms: {})
    purchase = PassPurchase.create!(user: @buyer, app: @apps.first, marketing_offer: offer, number: SecureRandom.hex,
      paid: 18000, paid_at: Time.current, state: "paid", snapshot: { name: offer.name, activation: "first", days: 60, groups: { office: group } })
    PassCard.create!(pass_purchase: purchase, holder: holder, activate_by: deadline)
  end

  def voucher(discount = 2000, stack: true)
    offer = MarketingOffer.create!(name: "陪诊关怀券", kind: "coupon", enabled: true, terms: {})
    Coupon.create!(user: @buyer, app: @apps.first, marketing_offer: offer, state: "available", source: "claim",
      starts_at: 1.day.ago, expires_at: 2.days.from_now,
      snapshot: { name: offer.name, scope: "all", minimum: 0, discount: discount, points: stack })
  end

  def grant_points(amount)
    Points::Ledger.new(@buyer).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex,
      app: @apps.first, amount: amount, remark: "陪诊赠分")
  end
end
