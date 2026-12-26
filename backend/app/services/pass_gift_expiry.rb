# A gift's deadline determines availability, even when its job is late.
# Only the original, immutable gift can close the current round.
class PassGiftExpiry
  def self.call(event_id)
    return unless Marketing.plans == PeizhenMarketing
    gift = MarketingEvent.find_by(id: event_id, kind: "plan", action: "gift")
    return unless gift

    PassCard.transaction(requires_new: true) do
      User.lock.find(gift.user_id)
      card = PassCard.lock.find_by(id: gift.pass_card_id, holder_id: gift.user_id, gift_key: gift.number)
      next unless card && card.gift_until && card.gift_until <= Time.current

      raise Marketing::Denied unless current!(card).id == gift.id
      # created_at is processing time, expired_at is the original deadline.
      expiry = card.gift_until.iso8601(6)
      card.update!(gift_key: nil, gift_until: nil)
      MarketingEvent.create!(kind: "plan", action: "gift_expired", number: gift.number, pass_card: card,
        user_id: gift.user_id, facts: { card: card.id, gift_event_id: gift.id }, result: { expired_at: expiry })
    end
  end

  def self.current!(card)
    gift = card.marketing_events.find_by(kind: "plan", action: "gift", number: card.gift_key, user_id: card.holder_id)
    unless gift && card.pass_purchase.user_id == card.holder_id && gift.facts["card"] == card.id &&
        card.gift_until && Time.iso8601(gift.facts.fetch("deadline")).utc.as_json == card.gift_until.utc.as_json
      raise Marketing::Denied
    end
    gift
  rescue KeyError, ArgumentError, TypeError
    raise Marketing::Denied
  end
end
