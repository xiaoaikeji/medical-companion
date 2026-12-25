module Appointments
  # The pass ledger owns all balance changes. Bind its existing hold to the
  # original order before changing either side, including on cancellation.
  module Redemption
    module_function

    def held!(order)
      terms = order.checkout
      card = PassCard.lock.find_by!(id: terms.fetch("card_id"), holder_id: order.user_id)
      purchase = PassPurchase.lock.find(card.pass_purchase_id)
      bucket, item = terms.values_at("bucket", "item")
      entry = card.pass_entries.lock.find_by!(number: order.order_no, user_id: order.user_id,
        kind: "use", state: "held", units: 1, bucket: bucket, item: item)
      hold = MarketingEvent.lock.find_by!(kind: "plan", action: "hold", pass_entry: entry, pass_card: card,
        user_id: order.user_id, number: order.order_no)
      unless Marketing.plans == PeizhenMarketing && terms["units"] == 1 && item == order.item["code"] &&
          purchase.state == "paid" && !card.gifting? && !card.pass_entries.exists?(kind: "refund", state: "held") &&
          card.groups.fetch(bucket).fetch("items").include?(item) && card.remaining.fetch(bucket) >= 0 &&
          hold.facts.values_at("card", "bucket", "item", "beneficiary") == [ card.id, bucket, item, order.user_id ] &&
          hold.facts.dig("slot", "selected_skill_ids") == order.snapshot["selected_skill_ids"] &&
          !MarketingEvent.exists?(kind: "plan", action: "use", number: order.order_no)
        raise Marketing::Pending
      end
      entry
    rescue ActiveRecord::RecordNotFound, KeyError, Marketing::Pending, TypeError
      raise Catalog::Error, "请核实原单次卡、占用记录与售后状态"
    end

    def start_entry!(order, at)
      return unless order.checkout["choice"] == "card"
      entry = held!(order)
      card = entry.pass_card
      terms = card.pass_purchase.snapshot
      active = card.activated_at && card.activated_at <= at && card.expires_at && at < card.expires_at
      first = !card.activated_at && !card.expires_at && terms["activation"] == "first" &&
        (!terms["activate_days"] || card.activate_by) && (!card.activate_by || at < card.activate_by)
      unless terms["activation"].in?(%w[first purchase]) && terms["days"].is_a?(Integer) && terms["days"].positive? &&
          (active || first) && at >= entry.created_at
        raise Catalog::Error, "次卡已过期或激活依据不完整，请客服核实延期或退款"
      end
      entry
    end

    def verify_use!(order, row, outcome, at, existing: false)
      terms = order.checkout
      raise Marketing::Pending unless terms["choice"] == "card" && terms["units"] == 1 &&
        [ row.pass_card_id, row.bucket, row.item, row.units ] == terms.values_at("card_id", "bucket", "item", "units")
      if outcome == "confirmed"
        valid_state = order.status == "in_service" || (existing && order.status.in?(%w[pending_completion completed]) && order.fulfillment["ended_at"])
        raise Marketing::Pending unless valid_state && at && order.fulfillment["started_at"] == at.iso8601(6) &&
          order.fulfillment["pass_entry_id"] == row.id
      else
        raise Marketing::Pending unless order.details.dig("unfulfilled", "pass_entry_id") == row.id
      end
    end

    def cancel!(order, reason)
      entry = held!(order) if order.checkout["choice"] == "card"
      order.details["unfulfilled"] = { "reason" => reason, "at" => Time.current.iso8601(6),
        "refund_due" => order.paid - order.refunded, "pass_entry_id" => entry&.id,
        "benefits_pending" => order.checkout["coupon_id"].present? || order.checkout["points"].to_i.positive?,
        "compensation" => "review" }.compact
      yield
      Marketing::Passes.use!(entry: entry, outcome: "closed") if entry
    end
  end
end
