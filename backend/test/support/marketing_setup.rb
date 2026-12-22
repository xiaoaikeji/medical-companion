require_relative "example_catalog"
require_relative "demo_incentives"
require_relative "shop_points"

module MarketingSetup
  def setup_marketing(kind = "service")
    @prior = [ Marketing.coupons, Marketing.plans, Marketing.checkout, Catalog.policy, Catalog.source, Memberships.policy, Points.policy ]
    @actor = create_authorized_admin!(role: "super_admin", username: "market_manager")
    @user = User.create!(platform: "wechat", nickname: "小琳")
    @other = User.create!(platform: "wechat", nickname: "小海")
    @origin_app = App.create!(provider: "wechat", appid: "market-test", nickname: "商城", status: "active", appsecret: SecureRandom.hex)
    UserApp.create!(user: @user, app: @origin_app, openid: "buyer")
    Catalog.policy = ExampleCatalog
    @root = Category.create!(kind: kind, name: "生活")
    @category = Category.create!(kind: kind, name: "日常", parent: @root)
    @plan_category = Category.create!(kind: "plan", name: "推荐")
    Catalog.source = ExampleCatalog::Source.new(kind, %w[P1 P2 P3].map { |id| Catalog::Item.new(id, "同名", @category.id, true) })
    Marketing.coupons = Marketing.plans = Marketing.checkout = DemoIncentives
    Memberships.policy = DemoIncentives::ServiceMembership
    Points.policy = ShopPoints
  end

  def restore_marketing
    Marketing.coupons, Marketing.plans, Marketing.checkout, Catalog.policy, Catalog.source, Memberships.policy, Points.policy = @prior
  end

  def coupon_fields
    { name: "春季礼券", stock: "10", per_user: "2", discount: "20", minimum: "200", scope: "category", category_id: @root.id.to_s,
      period: "days", days: "10", enabled: "1", reason: "首发", version: "0" }
  end

  def plan_fields
    { name: "组合次卡", stock: "3", per_user: "1", price: "30", activation: "first", activate_days: "30", days: "60",
      category_id: @plan_category.id.to_s, enabled: "1", reason: "首发", gift: "1", version: "0",
      groups: { "0" => { title: "任选", units: "2", items: %w[P1 P2] }, "1" => { title: "单项", units: "1", items: %w[P3] } } }
  end

  def offer(kind, **changes)
    attrs = (kind == "plan" ? plan_fields : coupon_fields).merge(changes).deep_stringify_keys
    Marketing::Configuration.save!(MarketingOffer.new(kind: kind), attrs, actor: @actor)
  end

  def issue(row, number = "A", user: @user)
    Marketing::Coupons.issue!(offer: row, user: user, number: number, source: "claim")
  end

  def reserve(plan, number = "B", user: @user)
    Marketing::Passes.reserve!(offer: plan, user: user, number: number, version: plan.lock_version)
  end

  def buy(plan, number = "B")
    order = reserve(plan, number)
    Marketing::Passes.settle!(purchase: order, outcome: "paid", cents: order.snapshot["price"], paid_at: Time.current)
  end
end
