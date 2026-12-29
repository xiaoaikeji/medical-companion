module PeizhenMarketing
  module_function

  def lock_grant(admin) = PeizhenMemberships.lock_grant(admin)

  def permissions(admin, scope)
    return [] unless admin.role.in?(%w[super_admin operator customer_service])

    rights = [ :records, :replace, :extend, :refund, scope.global_admin? ? :all_logs : :own_logs ]
    rights << :offers if scope.global? && admin.role != "customer_service"
    rights.concat(%i[configure manage issue]) if Directory::Change.manage?(scope, admin)
    rights
  end

  # Returning the coupon already consumed this order's single remedy.
  # A later use of that coupon is evaluated against its own order.
  def allow_replacement?(coupon)
    !Order.appointments.exists?(order_no: coupon.order_number, user_id: coupon.user_id,
      status: "completed", payment_status: "covered")
  end

  def newcomer?(user, offer, number)
    return false unless number == "welcome.#{offer.id}.#{user.id}"

    previous = AccountHandover.ancestors_of(user.id)
    # Issuance channels share the same original offer. Replacements are
    # excluded by allocations and never create another newcomer allowance.
    !offer.allocations.exists?(user_id: previous) &&
      !MarketingEvent.exists?(user_id: previous, kind: "coupon", action: "issue",
        number: previous.map { |id| "welcome.#{offer.id}.#{id}" })
  end

  def commission(service, policy)
    terms = policy.slice("rate_bps", "overtime_bps", "settle_days").merge(service.rules.fetch("commission", {}))
    terms.except!("rate_bps") if terms["mode"] == "fixed"
    terms
  end

  def check_payment_time!(deadline, paid_at)
    return unless deadline && paid_at
    raise Marketing::Error, "请核对实际付款时间" unless paid_at.is_a?(Time)
    return if paid_at.floor(6) <= Time.iso8601(deadline)

    raise Marketing::Pending, "实际付款晚于支付截止时间，请核对原交易，保留原占用"
  end

  def offset(item, due, available)
    convert(Service.find_by!(code: item).points_rule, due, available)
  end

  def convert(rule, due, available)
    return [ 0, 0 ] unless rule["redeem"]

    per = rule.fetch("per_yuan")
    cents = [ due, due * (rule.fetch("cap").to_d * 100).to_i / 10_000, available * 100 / per ].min
    [ (cents * per + 99) / 100, cents ]
  end

  def refund(terms, prior, total)
    total == terms["payable"] ? [ terms["points"], true ] : [ 0, false ]
  end

  def purchase_rewards(order)
    { membership: Memberships.enabled?, points: Points.enabled? ? PeizhenPoints.reward(order.paid, order.snapshot.fetch("reward", 0)) : 0 }
  end

  def restock?(order)
    !order.pass_card.pass_entries.where(kind: "use", state: %w[confirmed returned]).exists?
  end

  def return_coupon?(order) = true

  def revoke_points(order, grant, prior, total)
    PeizhenPoints.suggested_recovery(grant: grant, net_cents: order.paid - total, rate: order.snapshot.fetch("reward"))
  end

  def reference(order, card, bucket, units)
    groups = order.snapshot.fetch("groups")
    return if groups.values.any? { |g| g["reference_cents"] } && groups.values.any? { |g| !g["reference_cents"] }

    weight = ->(key) { groups.fetch(key).fetch("reference_cents", 1) }
    total = groups.sum { |key, g| weight.call(key) * g.fetch("units") }
    prior = card.pass_entries.where(kind: "refund", state: "confirmed").sum { |row| weight.call(row.bucket) * row.units }
    share = ->(part) { Rational(order.paid * part, total).round }
    share.call(prior + units * weight.call(bucket)) - share.call(prior)
  end

  def allow_refund?(order, card, bucket, units, cents)
    pending = Order.appointments.where(user_id: card.holder_id)
      .where("checkout->>'card_id' = ? AND details#>>'{redemption,state}' = 'requested'", card.id.to_s)
    !pending.exists? && reference(order, card, bucket, units) == cents
  end
end
