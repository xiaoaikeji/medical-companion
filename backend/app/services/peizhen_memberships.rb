# Only call from verified order, card and settlement handlers. A card buyer
# and the user redeeming a visit can be different accounts.
module PeizhenMemberships
  def self.label = "会员"
  def self.basic_name = "普通会员"
  def self.default_basis = "count"
  def self.default_discount = { "minimum" => 20_000, "discount" => 1000 }

  def self.progress_hints
    { "有效次数" => "付费服务完成后计 1 次，全额退款后不再计入。用卡预约要核销并完单才算，退次后扣回。",
      "累计消费" => "包含本人已完成的付费服务和购卡实付，减去已退金额。用卡时不重复计钱，会费、加时费不计入。" }
  end

  def self.lock_grant(admin)
    Setting.lock.find_by(key: "admin_user_access:#{admin.id}")
  end

  def self.permissions(admin, scope)
    return [] unless admin.role.in?(%w[super_admin operator customer_service])
    # Target checks use UserAccess#users at read and commit, never during sidebar rendering.

    rights = %i[read review]
    if admin.role.in?(%w[operator super_admin])
      rights << :gift
      rights << :configure if scope.global?
    end
    rights << :all_logs if scope.global_admin?
    rights
  end

  def self.pending_redemption(account, record)
    order = return_order(record)
    Appointments::ServiceRefundLevel.new(order, {}, nil).pass_projection(account).first if order
  end

  def self.return_order(record)
    return unless record.number.match?(/\Ause\.\d+\z/)
    Order.appointments.where(user_id: record.user_id)
      .find_by("details#>>'{redemption,state}' = 'requested' AND details#>>'{fulfillment,pass_entry_id}' = ?", record.number.delete_prefix("use."))
  end

  # Other requests may still be pending. Preserve an explicit retention or
  # an unchanged recommendation, never apply a superseded downgrade.
  def self.redemption_decision_applies?(record, decision, actual)
    return false unless return_order(record)
    prior = decision.fetch("proposal")
    prior["source"] == actual["source"] && (decision["choice"] == "keep" ||
      prior.values_at("basis", "threshold", "target") == actual.values_at("basis", "threshold", "target"))
  end

  def self.contribution(kind, amount, returned)
    case kind
    when "service" then [ amount.positive? ? 1 : 0, amount ]
    when "card" then [ 0, amount ]
    when "redemption" then [ returned ? 0 : 1, 0 ]
    else raise Memberships::Error, "请核对原单类型"
    end
  end

  # Store the accepted discount with the new order. Pass the actual reduction
  # (zero if another offer won) back with completion, never today's price.
  def self.benefit(buyer:, service:, subtotal:, kind:)
    return unless kind == "service"

    Memberships::Account.read(buyer).benefit(service: service, subtotal: subtotal)
  end

  # paid_cents excludes coupons, point offsets and any other non-cash benefits.
  def self.completed!(buyer:, app:, number:, kind:, paid_cents:, completed:, issued: false, redeemed: false, snapshot: nil)
    return unless completed == true && kind.in?(%w[service card redemption])
    return if kind == "card" && issued != true
    return if kind == "redemption" && redeemed != true
    return if kind != "redemption" && paid_cents == 0
    raise Memberships::Denied unless buyer.platform == "wechat" && app&.code_capable?

    Memberships::Account.write(buyer) do |account|
      account.complete!(number: number, kind: kind, cents: paid_cents, app: app, snapshot: snapshot)
    end
  end

  def self.request_refund!(buyer:, original:, number:, cents:, intent: "progress")
    Memberships::Account.write(buyer) do |account|
      account.request_refund!(number: number, original: original, cents: cents, intent: intent)
    end
  end

  # Only a confirmed return of a redeemed visit or a covered upgrade uses zero.
  def self.resolve_refund!(buyer:, number:, outcome:, cents:)
    Memberships::Account.write(buyer) do |account|
      account.resolve_refund!(number: number, outcome: outcome, cents: cents)
    end
  end
end
