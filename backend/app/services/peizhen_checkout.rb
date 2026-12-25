# Invocation boundary for verified order handlers. No public payment callbacks.
module PeizhenCheckout
  module_function

  def preview(user:, app:, service:, slot:, choice:, coupon: nil, use_points: true)
    row = Service.find_by!(code: service)
    verify!(user, app)
    Marketing::Checkout.preview(user: user, item: row.code, cents: row.price, choice: choice,
      coupon: coupon, use_points: use_points, slot: slot, origin: app.id)
  end

  def verify!(user, app)
    unless app&.code_capable? && app.accessible? && user.platform == "wechat" && user.status == "active" &&
        UserApp.for_app(app).exists?(user_id: user.id, status: "active")
      raise Marketing::Denied
    end
  end

  def conditions(user, item, cents, slot, origin)
    raise Marketing::Denied unless slot.is_a?(Hash) && origin
    verify!(user, App.find(origin))
    row = Service.find_by!(code: item)
    raise Marketing::Error, "服务价格已变化，请重新试算" if cents != row.price
    raise Marketing::Denied if slot.key?(:redemption) || slot.key?(:now) || slot.key?(:service)
    if slot[:staff].is_a?(Hash) && slot[:staff].key?(:taker_id)
      slot = slot.merge(staff: slot[:staff].merge(buyer_id: user.id))
    end
    booking = ServiceBooking.check!(service: row, **slot)
    policy = Setting.find_by(key: "commission")&.settings || {}
    booking["commission"] = PeizhenMarketing.commission(row, policy)
    terms = { "service" => booking, "origin" => origin, "buyer" => user.id }
    if Points.enabled?
      terms["point_rules"] = row.points_rule
      terms["point_version"] = Points::Settings.current.revision
      terms["available"] = Points::Book.read(user).available
    end
    terms
  end

  def appointment_price(user:, service:, price:, choice:, coupon:, use_points:)
    raise Marketing::Denied unless Marketing.checkout == PeizhenMarketing
    terms = { "choice" => choice, "discount" => 0, "points" => 0, "offset" => 0, "use_points" => use_points }
    if Points.enabled?
      terms["point_rules"] = service.points_rule
      terms["point_version"] = Points::Settings.current.revision
      terms["available"] = Points::Book.read(user).available
      terms["note"] = "该服务未开启积分抵扣" if use_points && !terms.dig("point_rules", "redeem")
    end
    terms["commission"] = PeizhenMarketing.commission(service, Setting.find_by(key: "commission")&.settings || {})
    Marketing::Checkout.calculate(user: user, item: service.code, cents: price, choice: choice,
      coupon: coupon, use_points: use_points, result: terms)
  end

  def choices(user:, app:, service:, slot:)
    base = { user: user, app: app, service: service, slot: slot }
    paths = [ [ "原价", "none", nil, false ] ]
    paths << [ "仅积分", "none", nil, true ] if Points.enabled?
    paths << [ "会员", "member", nil, true ] if Memberships.enabled?
    if Marketing.coupons
      Coupon.where(user: user).with_status("available").order(:expires_at, :id).each do |coupon|
        paths << [ "#{coupon.snapshot['name']} ##{coupon.id}", "coupon", coupon, true ]
      end
    end
    paths.map do |title, choice, coupon, points|
      preview(**base, choice: choice, coupon: coupon, use_points: points).merge("title" => title,
        "expires" => coupon&.expires_at)
    end.sort_by { |row| [ row["payable"] || Float::INFINITY, row["points"].to_i ] }
  end

  def cards(user:, service:, at:)
    PassCard.where(holder: user, pass_purchase: service.related_purchases).includes(:pass_entries, :pass_purchase).order(:id).flat_map do |card|
      card.groups.filter_map do |bucket, group|
        next unless group["items"].include?(service.code)
        error = Marketing::Passes.preview(card: card, user: user, bucket: bucket, item: service.code, at: at)
        { id: card.id, name: card.pass_purchase.snapshot.fetch("name"), group: group["title"],
          left: card.remaining[bucket], error: error }
      end
    end
  end

  def confirm!(user:, app:, slot:, expected:, number:, deadline:)
    Marketing::Checkout.confirm!(user: user, app: app, number: number, deadline: deadline,
      expected: expected, item: expected.fetch("item"), cents: expected.fetch("price"), slot: slot, origin: app.id,
      choice: expected.fetch("choice"), use_points: expected.fetch("use_points"),
      coupon: (Coupon.find(expected["coupon_id"]) if expected["coupon_id"]))
  end

  def lock!(user, app, item)
    Category.synchronize!(shared: true)
    Setting.where(key: %w[points booking commission]).order(:key).lock("FOR SHARE").load
    UserApp.for_app(app).lock.find_by!(user: user, status: "active")
    verify!(user, app)
    Service.lock("FOR SHARE").find_by!(code: item)
  end

  def complete!(user:, number:)
    Marketing.run("checkout", "complete", user: user, number: number, active: false) do
      events = MarketingEvent.where(kind: "checkout", user: user)
      paid = events.find_by!(number: number, action: "settle")
      raise Marketing::Denied unless paid.result.fetch("paid")
      confirmed = events.find_by!(number: number, action: "confirm")
      terms = confirmed.result
      total = events.where(action: "refund").where("facts ->> 'original' = ?", number).sum("(result ->> 'refunded')::bigint").to_i
      if (id = confirmed.facts["order_id"])
        order = Order.appointments.lock.find_by!(id: id, user_id: user.id, order_no: number)
        raise Marketing::Pending unless order.completed_at && order.status == "completed" && order.refunded == total &&
          order.fulfillment["completion_method"] && order.fulfillment.dig("termination", "refund_target").to_i <= total
      end
      net = terms.fetch("payable") - total
      rate = terms.dig("point_rules", "reward").to_i
      grant = PeizhenPoints.completed!(buyer: user, app: confirmed.app, number: number, net_cents: net, rate: rate) if rate.positive?
      if Memberships.enabled? && net.positive?
        PeizhenMemberships.completed!(buyer: user, app: confirmed.app, number: number, kind: "service", paid_cents: net,
          completed: true, snapshot: terms["member"])
      end
      { result: { grant: grant&.id, net: net, membership: Memberships.enabled? && net.positive? } }
    end
  end

  # Returning a still-valid benefit does not require attributing fault.
  # A paid cancellation needs a confirmed refund before any reversal.
  def verify_return!(user, number, responsibility, cents)
    original = Order.lock.find_by(order_no: number, user: user)
    raise Marketing::Pending if original&.service_refunds&.any? ||
      (original&.payment_status == "covered" && original.status == "completed")
    original = nil unless original&.status == "cancelled"
    raise Marketing::Pending if original&.cancellation.present? && original.paid.positive?
    return if responsibility.in?(%i[user platform])

    raise Marketing::Pending unless original&.payment_status == "covered" && cents == 0 && responsibility.in?(%i[unknown taker]) &&
      original.cancellation["party"] == responsibility.to_s && original.details.dig("unfulfilled", "benefits_pending")
  end

  def reverse!(user, number, terms, refund, cents, total)
    completed = MarketingEvent.find_by(kind: "checkout", action: "complete", number: number, user: user)
    return unless completed

    if completed.result["grant"]
      facts = { grant: PointOperation.find(completed.result["grant"]), net_cents: terms["payable"] - total,
        rate: terms.dig("point_rules", "reward") }
      amount = PeizhenPoints.suggested_recovery(**facts)
      PeizhenPoints.recover!(**facts, amount: amount, number: refund)
    end
    if completed.result["membership"]
      PeizhenMemberships.request_refund!(buyer: user, original: number, number: refund, cents: cents)
      PeizhenMemberships.resolve_refund!(buyer: user, number: refund, outcome: "success", cents: cents)
    end
  end
end
