module Appointments
  class PassReturnPlan
    attr_reader :entry

    def initialize(order)
      @order = order
    end

    def facts
      order, data = @order, @order.fulfillment
      terms = order.checkout
      unless Marketing.plans == PeizhenMarketing && order.status == "completed" && data["state"] == "completed" &&
          order.completed_at && order.payment_status == "covered" && order.paid == 0 && order.payable == 0 &&
          !order.payment_no && !order.paid_at && !order.payment["issue"] && order.refund_status == "none" &&
          order.refunded == 0 && order.refund_items.empty? && order.cancellation.blank? && !order.supplement? &&
          order.payment.slice("channel", "transaction_no", "trade_state", "paid_cents", "paid_at", "closed_at").empty? &&
          terms&.dig("choice") == "card" && terms.values_at("points", "offset", "discount") == [ 0, 0, 0 ] &&
          !terms["coupon_id"] && order.details.dig("benefits", "state") == "redemption" &&
          data["pass_entry_id"] && order.details.dig("benefits", "entry_id") == data["pass_entry_id"]
        raise Catalog::Error, "仅办理已完单、原卡核销尚未退回的预约"
      end
      origin = App.lock("FOR SHARE").find(order.app_id)
      PeizhenCheckout.verify!(order.user, origin)
      raise Patients::Denied unless order.source.slice("appid", "platform") == Order.origin_for(origin).slice("appid", "platform")
      UserApp.for_app(origin).lock("FOR SHARE").find_by!(user_id: order.user_id, status: "active")
      Completion.verify_round!(order)
      start = Time.zone.iso8601(data.fetch("started_at"))
      finish = Time.zone.iso8601(data.fetch("ended_at"))
      partial = data["completion_method"] == "partial" && data.dig("termination", "result") == "partial" &&
        data.dig("termination", "pass") == "keep" && finish > start
      normal = data["completion_method"].in?(%w[confirmed auto_completed]) && !data["termination"] && data["completion_submitted_at"] == data["ended_at"]
      unless (normal || partial) && order.taker&.user_id == order.assignment.fetch("taker_user_id") &&
          Time.iso8601(order.payment.fetch("covered_at")) <= start && start <= finish && finish <= order.completed_at &&
          order.completed_at <= Time.current && order.details.fetch("fulfillment_events").any? { |e| e["action"].in?(%w[started assisted]) && e["attempt_no"] == data["attempt_no"] }
        raise Catalog::Error, "请核实原单履约与中断处理结果"
      end

      card = PassCard.lock.find_by!(id: terms.fetch("card_id"), holder_id: order.user_id)
      purchase = PassPurchase.lock.find(card.pass_purchase_id)
      if purchase.state != "paid" || card.gifting? || card.pass_entries.exists?(kind: "refund", state: "held")
        raise Catalog::Error, "请先核实转赠、退卡或冻结状态，作废卡不可恢复"
      end
      Settlement.new(order).verify_settled!(redeemed: true)
      @entry = card.pass_entries.lock.find(data.fetch("pass_entry_id"))
      events = MarketingEvent.lock.where(kind: "plan", pass_card: card, user_id: order.user_id, number: order.order_no, pass_entry: entry)
      hold = events.find_by!(action: "hold")
      use = events.find_by!(action: "use", pass_purchase: purchase)
      completion = events.find_by!(action: "complete", app_id: origin.id, pass_purchase: purchase)
      group = card.groups.fetch(entry.bucket)
      remaining = card.remaining.fetch(entry.bucket)
      unless purchase.paid_at && purchase.paid_at <= start && purchase.paid.is_a?(Integer) && purchase.paid >= 0 &&
          terms.values_at("name", "group") == [ purchase.snapshot.fetch("name"), group.fetch("title") ] &&
          group.fetch("durations").fetch(entry.item) == order.item["duration"] &&
          hold.facts.values_at("card", "bucket", "item", "beneficiary") == [ card.id, entry.bucket, entry.item, order.user_id ] &&
          hold.facts.dig("slot", "selected_skill_ids") == order.snapshot["selected_skill_ids"] &&
          use.facts.values_at("id", "outcome") == [ entry.id, "confirmed" ] && use.facts["at"] == start.as_json &&
          completion.facts["id"] == entry.id && [ true, false ].include?(completion.result["progress"]) && !use.result["progress"] &&
          !MarketingEvent.exists?(kind: "plan", action: "return_use", number: order.order_no) &&
          group.fetch("items").include?(entry.item) && remaining.between?(0, group.fetch("units") - 1) &&
          card.activated_at && card.expires_at && card.activated_at <= start && start < card.expires_at
        raise Marketing::Pending
      end
      gift = verify_holder!(card, purchase) if purchase.user_id != order.user_id
      { "entry_id" => entry.id, "card_id" => card.id, "name" => purchase.snapshot.fetch("name"), "group" => group.fetch("title"),
        "bucket" => entry.bucket, "remaining" => remaining, "units" => group["units"], "expired" => card.expires_at <= Time.current,
        "activated_at" => card.activated_at.iso8601(6), "expires_at" => card.expires_at.iso8601(6), "gift" => !!gift,
        "evidence" => Checkout.fingerprint([ purchase.id, purchase.user_id, hold.id, use.id, completion.id, gift ].to_json), "progress" => completion.result["progress"],
        "partial" => partial, "version" => order.lock_version,
        "revision" => Checkout.fingerprint([ purchase.snapshot, card.updated_at, entry.updated_at, card.pass_entries.order(:id).pluck(:id, :state) ].to_json) }
    rescue ActiveRecord::RecordNotFound, Marketing::Error, KeyError, TypeError, ArgumentError
      raise Catalog::Error, "请核实原卡、持有人、核销及完单凭证"
    end

    private

    def verify_holder!(card, purchase)
      raise Marketing::Pending unless purchase.snapshot["gift"] && purchase.snapshot["activation"] == "first"
      receive = MarketingEvent.lock.find_by!(kind: "plan", action: "receive", pass_card: card, user_id: @order.user_id)
      raise Marketing::Pending unless receive.facts.values_at("owner", "card") == [ purchase.user_id, card.id ] &&
        MarketingEvent.exists?(kind: "plan", action: "gift", number: receive.number, pass_card: card, user_id: purchase.user_id)
      receive.id
    end
  end
end
