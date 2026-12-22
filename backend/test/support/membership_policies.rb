module ShopMembership
  def self.label = "商城会员"
  def self.business_name = "商品"
  def self.basic_name = "普通会员"
  def self.default_basis = "amount"
  def self.metrics = %w[amount]
  def self.permissions(admin, scope)
    scope.global_admin? ? %i[read configure gift review all_logs] : [ :read ]
  end

  def self.contribution(kind, amount, returned) = [ 0, amount ]
end

module HomeMembership
  def self.label = "家政会员"
  def self.business_name = "服务"
  def self.basic_name = "普通会员"
  def self.default_basis = "count"
  def self.metrics = %w[count]
  def self.permissions(admin, scope) = ShopMembership.permissions(admin, scope)
  def self.contribution(kind, amount, returned) = [ amount.positive? ? 1 : 0, 0 ]
end
