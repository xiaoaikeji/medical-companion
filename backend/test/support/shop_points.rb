# Test-only integration. The host owns both the decisions and the event timing.
module ShopPoints
  def self.label = "成长值"
  def self.titles = { "grant" => "签收奖励", "revoke" => "退货回收" }
  def self.default_days = 30
  def self.allow_debt? = false
  def self.return_expiry(now, responsibility, previous) = [ now, false ]

  def self.permissions(admin, scope)
    return [ :read, :adjust, :configure, :all_logs ] if scope.global_admin?
    return [ :read, :own_logs ] if admin.role == "operator"

    []
  end

  def self.delivered(user, number)
    Points::Ledger.new(user).grant!(source: "shop", number: number, key: "delivery-#{number}",
      amount: 80, remark: "签收奖励")
  end

  def self.returned(user, grant, number)
    Points::Ledger.new(user).revoke!(grant: grant, number: number, key: "return-#{number}",
      amount: 80, remark: "退货回收")
  end
end
