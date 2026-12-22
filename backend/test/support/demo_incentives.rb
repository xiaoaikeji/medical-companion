module DemoIncentives
  def self.permissions(admin, scope)
    scope.global_admin? ? %i[offers manage records issue configure replace refund redeem extend all_logs] : %i[records]
  end

  def self.newcomer?(user, offer, number) = number == "signup.#{user.id}"
  def self.allow_refund?(order, card, bucket, units, cents) = cents == units * 1000
  def self.restock?(order) = true
  def self.revoke_points(order, grant, prior, total) = grant.amount * total / order.paid - grant.amount * prior / order.paid
  def self.return_coupon?(order) = true
  def self.refund(terms, prior, total)
    paid = terms.fetch("payable")
    points = terms.fetch("points")
    [ points * total / paid - points * prior / paid, total == paid ]
  end
  def self.purchase_rewards(order) = { membership: true, points: order.paid / 100 }
  def self.allows_user?(card, beneficiary) = true
  def self.count_use?(row) = true
  def self.offset(item, due, available)
    units = [ available, due / 10 ].min
    [ units, units ]
  end

  module ServiceMembership
    def self.label = "会员"
    def self.basic_name = "普通会员"
    def self.default_basis = "count"
    def self.permissions(admin, scope) = scope.global_admin? ? %i[read review configure gift all_logs] : %i[read]
    def self.contribution(kind, amount, returned) = [ kind == "redemption" && !returned ? 1 : 0, amount ]
  end
end

module ShopIncentives
  def self.permissions(admin, scope) = DemoIncentives.permissions(admin, scope)
  def self.newcomer?(user, offer, number) = number == "first-purchase.#{user.id}"
  def self.allow_refund?(order, card, bucket, units, cents) = cents == units * 1000 && bucket == "任选"
  def self.restock?(order) = false
end
