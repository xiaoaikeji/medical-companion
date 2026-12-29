# Personal rewards follow the already verified account, never a phone number or a service recipient.
module PeizhenPoints
  def self.label = "积分"
  def self.unit = "分"
  def self.source_name(source) = { "service" => "陪诊服务", "checkout" => "服务订单", "pass" => "购买套餐" }.fetch(source, source)
  def self.titles = { "grant" => "消费赠分", "revoke" => "退款追回", "return" => "退款退分" }
  def self.covered_hold?(user, order_id, number, amount)
    order = Order.find_by(id: order_id, user: user, order_no: number, status: "pending_settlement", priced: true, payable: 0)
    order&.checkout&.fetch("points", nil) == amount
  end

  def self.default_days = 365
  def self.allow_debt? = true

  def self.lock_grant(admin)
    Setting.lock.find_by(key: "admin_user_access:#{admin.id}")
  end

  def self.permissions(admin, scope)
    return [] unless Admin::ROLES.key?(admin.role)
    return [ :read ] if admin.role == "customer_service"

    rights = [ :read, scope.global_admin? ? :all_logs : :own_logs ]
    if admin.role.in?(%w[super_admin operator])
      rights << :adjust
      rights << :configure if scope.global?
    end
    rights
  end

  def self.expired_point_days(record = Setting.find_by(key: "marketing"))
    days = (record&.settings || {}).fetch("expired_point_days", 7)
    raise Points::Mismatch, "请核实退分补用期限" unless days.is_a?(Integer) && days.positive?
    days
  end

  def self.return_expiry(now, responsibility, previous)
    raise Points::Pending, "请先核实退款责任" unless responsibility.in?(%i[user platform])
    return [ Time.iso8601(previous), false ] if responsibility == :user && previous

    [ now + expired_point_days.days, responsibility == :user ]
  end

  def self.reward(net_cents, rate)
    unless [ net_cents, rate ].all? { |n| n.is_a?(Integer) && n >= 0 }
      raise Points::Error, "请核对净实付和成交时赠分比例"
    end
    net_cents * rate / 100
  end

  # The future order service supplies eligible net cents and the rate fixed at purchase.
  def self.completed!(buyer:, app:, number:, net_cents:, rate: 1, order_id: nil)
    raise Points::Denied unless app&.code_capable? && buyer.platform == "wechat"

    amount = reward(net_cents, rate)
    return if amount.zero?

    Points::Ledger.new(buyer).grant!(key: "service:#{number}", source: "service", number: number, amount: amount,
      remark: "服务完单", app: app, order_id: order_id)
  end

  def self.suggested_recovery(grant:, net_cents:, rate:, waived: 0)
    raise Points::Error unless grant.is_a?(PointOperation) && grant.persisted? && grant.kind == "grant"

    recovery(Points::Book.read(grant.user), grant, net_cents, rate, waived)
  end

  # Only for confirmed refund events with an unmodified system recommendation.
  def self.recover!(grant:, number:, amount:, net_cents:, rate:, waived: 0)
    facts = { grant: grant, net_cents: net_cents, rate: rate, waived: waived }
    if amount == 0
      raise Points::Conflict, "请重新核实退款积分" unless suggested_recovery(**facts).zero?
      return
    end

    Points::Ledger.new(grant.user).revoke!(grant: grant, key: "refund:#{number}:#{grant.id}",
      number: number, amount: amount, remark: "退款追回") do |book, original|
      unless amount == recovery(book, original, net_cents, rate, waived)
        raise Points::Conflict, "退款建议已变化，请重新核实"
      end
    end
  end

  def self.recovery(book, grant, net_cents, rate, waived)
    raise Points::Error unless waived.is_a?(Integer) && waived >= 0

    [ book.recoverable(grant) - reward(net_cents, rate) - waived, 0 ].max
  end
  private_class_method :recovery
end
