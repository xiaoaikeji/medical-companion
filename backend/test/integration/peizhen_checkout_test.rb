require "test_helper"

class PeizhenCheckoutTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = create_authorized_admin!(username: "operator", role: "operator")
    sign_in @admin
    @user, @other = %w[一禾 向南].map { |n| User.create!(platform: "wechat", nickname: n) }
    @a, @b = %w[city care].map do |name|
      app = App.create!(provider: "wechat", status: "active", appid: name, appsecret: SecureRandom.hex)
      [ @user, @other ].each { |u| UserApp.create!(app: app, user: u, openid: "uid-#{u.id}") }
      app
    end
    city = Area.create!(src: "local", src_id: 9130, fullname: "杭州市", name: "杭州", enabled: true)
    site = Hospital.create!(area: city, name: "西湖院区", address: "文一路", enabled: true)
    Setting.create!(key: "booking", settings: { "hospital_enabled" => true, "max_days" => 7 })
    @slot = { at: 1.day.from_now, hospital_id: site.id }
    @parent = Category.create!(name: "陪诊服务", kind: "service")
    @category = Category.create!(name: "门诊陪诊", kind: "service", parent: @parent)
    @regular = service("常规陪诊", 20_000)
    @special = service("专科陪诊", 24_000)
    @pickup = service("代取报告", 8000, Category.create!(name: "代办", kind: "service"))
    level = { "code" => "silver", "name" => "银卡", "rank" => 1, "enabled" => true, "count" => 3, "auto" => true,
      "minimum" => 20_000, "discount" => 1000, "services" => [ @regular.code, @special.code ], "overrides" => { @special.code => "off" } }
    Memberships::Rules.publish!(actor: @admin, version: 0, basis: "count", mode: "difference", reason: "开通", levels: [ level ])
    Memberships::Account.write(@user, actor: @admin, action: :gift) do |account|
      account.gift!(code: "silver", reason: "回访", expected: account.revision, key: "gift")
    end
    PeizhenPoints.completed!(buyer: @user, app: @a, number: "baseline", net_cents: 300_000)
    @plan = MarketingOffer.new(kind: "plan")
    @group = { "title" => "门诊", "items" => [ @regular.code, @special.code ], "units" => "2", "minutes" => "120" }
    @input = { "name" => "门诊陪诊双次卡", "version" => "0", "enabled" => "1", "activation" => "first", "gift" => "1",
      "price" => "360", "reason" => "门诊活动", "reward_enabled" => "1", "days" => "90", "groups" => { "0" => @group } }
    Marketing::Configuration.save!(@plan, @input, actor: @admin)
    @key = @plan.terms["groups"].keys.first
  end

  test "eligibility is resolved at issue and current prices and explicit exceptions govern each path" do
    assert_equal [ @regular.code, @special.code ], Catalog.options.search(category_id: @parent.id).map(&:id)
    coupon = issue("first")
    stacked = issue("stack", points: true)
    assert_equal 24_000, preview(service: @special, points: false)["payable"]
    assert_equal 22_000, preview(service: @special, coupon: coupon, points: false)["payable"]
    assert_equal 20_000, preview(choice: "none", points: false)["payable"]
    assert_equal 18_000, preview(choice: "none")["payable"]
    assert_equal 17_100, preview["payable"]
    assert_equal 18_000, preview(coupon: coupon)["payable"]
    assert_equal 16_200, preview(coupon: stacked)["payable"]
    assert preview(service: @pickup, coupon: coupon)["error"]
    added = service("新增门诊", 20_000)
    assert preview(service: added, coupon: coupon)["error"]
    fresh = Marketing::Coupons.issue!(offer: coupon.marketing_offer, user: @user, app: @a, number: "again", source: "claim")
    assert_equal 18_000, preview(service: added, coupon: fresh)["payable"]
    assert_equal 20_000, preview(service: added, points: false)["payable"]
    refute_includes @plan.terms["groups"][@key]["items"], added.code
    old = preview
    @regular.update!(price: 19_900, original_price: 23_900)
    assert_match(/1.00/, preview(coupon: coupon)["error"])
    assert_raises(Marketing::Error) { confirm("stale", old) }
    assert_equal [ 3000, 0, 3000 ], balance
    @regular.update!(price: 20_000)
    Points::Ledger.new(@user).hold!(key: "blocked", source: "service", number: "other", amount: 2300, deadline: 1.hour.from_now)
    assert_equal 18_300, preview["payable"]
    assert_equal 18_000, preview(coupon: coupon)["payable"]
    @regular.update!(rules: @regular.rules.merge("points" => { "redeem" => false }))
    assert_equal 19_000, preview["payable"]
    assert_equal 700, preview(service: @special)["points"]
    assert_raises(Marketing::Denied) { preview(coupon: coupon, user: @other) }
  end

  test "settlement excludes completion and net refunds reverse the original grants and offsets once" do
    confirm("closed")
    assert_equal [ 3000, 1900, 1100 ], balance
    assert_raises(Marketing::Pending) { settle("closed", "pending", 0) }
    assert_equal [ 3000, 1900, 1100 ], balance
    settle("closed", "closed", 0)
    assert_equal [ 3000, 0, 3000 ], balance
    confirm("paid")
    assert_raises(Marketing::Error) { settle("paid", "paid", 17_000) }
    assert_equal [ 3000, 1900, 1100 ], balance
    time = Time.current
    2.times { settle("paid", "paid", 17_100, time) }
    assert_equal [ 1100, 0, 1100 ], balance
    2.times { PeizhenCheckout.complete!(user: @user, number: "paid") }
    assert_equal [ 1271, 0, 1271 ], balance
    @regular.update!(price: 24_000, rules: @regular.rules.merge("points" => { "reward" => 0 }))
    [ [ "r1", 9000 ], [ "r2", 0 ], [ "r1", 9000 ], [ "r3", 8100 ] ].each do |id, amount|
      Marketing::Checkout.refund!(user: @user, number: "paid", refund: id, outcome: amount.zero? ? "failed" : "success",
        cents: amount, responsibility: :user)
      assert_equal id == "r3" ? 3000 : 1181, balance.last
    end
    assert_equal({ "count" => 0, "amount" => 0 }, progress)
    assert_raises(Marketing::Error) { Marketing::Checkout.refund!(user: @user, number: "paid", refund: "extra", outcome: "success", cents: 1, responsibility: :user) }
  end

  test "paid cards follow the holder and only completed redemptions count" do
    assert_raises(Marketing::Error) { buy(coupon: issue("bad")) }
    card = buy(coupon: issue("card", scope: "plans"))
    assert_equal 34_000, card.pass_purchase.paid
    forecast = PeizhenForecast.new("commission" => { "rate_bps" => 8000 }, "operations" => { "forecast" => { "cost_cents" => 800 } })
    assert_equal 40_000, forecast.estimate(@regular).last[:obligation]
    assert_equal 1, @regular.outstanding_cards
    assert_equal 0, @pickup.outstanding_cards
    get edit_admins_service_path(@regular)
    assert_response :success
    assert_equal 3340, balance.last
    assert_equal({ "count" => 0, "amount" => 34_000 }, progress)
    args = { card: card, user: @user, bucket: @key, item: @regular.code }
    assert_nil Marketing::Passes.preview(**args)
    assert_equal 2, card.remaining[@key]
    entry = Marketing::Passes.hold!(**args, number: "slot", slot: @slot)
    assert_equal 1, card.reload.remaining[@key]
    Marketing::Passes.use!(entry: entry, outcome: "closed")
    assert_equal 2, card.reload.remaining[@key]
    @regular.update!(rules: @regular.rules.merge("sale_closed" => true))
    assert_raises(Catalog::Error) { Marketing::Passes.price(offer: @plan, user: @user) }
    assert_nil Marketing::Passes.preview(**args)
    @regular.update!(enabled: false)
    assert Marketing::Passes.preview(**args)
    assert_raises(Catalog::Error) { Marketing::Passes.hold!(**args, number: "stopped", slot: @slot) }
    assert_equal 2, card.reload.remaining[@key]
    @regular.update!(enabled: true)
    entry = Marketing::Passes.hold!(**args, number: "visit", slot: @slot)
    Marketing::Passes.use!(entry: entry, outcome: "confirmed", at: Time.current)
    assert_equal 0, progress["count"]
    2.times { PeizhenPlans.complete!(entry: entry, app: @b) }
    assert_equal 1, progress["count"]
    assert_nil Marketing::Passes.preview(**args.merge(card: card.reload, item: @special.code))
    assert Marketing::Passes.preview(**args.merge(item: @pickup.code))
    assert_equal 1, card.remaining[@key]
    Marketing::Passes.return_use!(entry: entry, review_actor: @admin, reason: "核对原次")
    assert_equal 0, progress["count"]
    assert_equal 2, card.reload.remaining[@key]
    refute PeizhenMarketing.restock?(card.pass_purchase)
  end

  test "transfer cannot be repeated or reassigned by a former owner" do
    card = buy
    token = Marketing::Passes.gift!(card: card, user: @user, number: "send", deadline: 2.hours.from_now)
    assert Marketing::Passes.preview(card: card.reload, user: @user, bucket: @key, item: @regular.code)
    Marketing::Passes.receive!(token: token, user: @other)
    assert_equal @other, card.reload.holder
    assert_equal @user, card.pass_purchase.user
    assert_raises(Marketing::Denied) { Marketing::Passes.gift!(card: card, user: @other, number: "gift2", deadline: 1.hour.from_now) }
    assert_raises(Marketing::Denied) { Marketing::Passes.hold!(card: card, user: @user, number: "old", bucket: @key, item: @regular.code, slot: @slot) }
    assert_equal 3360, balance.last
    assert_equal 0, Points::Book.read(@other).available
    get admins_benefit_path("plan", card.pass_purchase, owner: @other.id)
    assert_response :ok
    assert_includes response.body, @user.display_name
    assert_includes response.body, @other.display_name
    get admins_benefit_path("plan", card.pass_purchase, owner: @user.id)
    assert_response :not_found
  end

  test "a group keeps its identity on rename and partial refunds do not restore stock" do
    card = buy
    @group.merge!("key" => @key, "title" => "复诊")
    Marketing::Configuration.save!(@plan, @input.merge("version" => @plan.lock_version.to_s), actor: @admin)
    assert_equal "复诊", @plan.terms.dig("groups", @key, "title")
    assert_equal "门诊", card.groups[@key]["title"]
    [ "failed", "success", "success" ].each_with_index do |outcome, n|
      entry = Marketing::Passes.request_refund!(user: @user, card: card.reload, number: "r#{n}", bucket: @key, units: 1, cents: 18_000)
      assert_equal 1, @plan.allocations.count
      Marketing::Passes.resolve_refund!(entry: entry, outcome: outcome, cents: outcome == "failed" ? 0 : 18_000)
      assert_equal [ 2, 1, 0 ][n], card.reload.remaining[@key]
    end
    assert_equal 0, @plan.allocations.count
    assert_equal 3000, balance.last
    assert_equal 0, progress["amount"]
  end

  test "a platform refund replaces an expired coupon once without reopening the offer" do
    coupon = issue("past")
    confirm("prior", preview(coupon: coupon))
    settle("prior", "paid", 18_000, Time.current)
    coupon.marketing_offer.update!(enabled: false)
    travel_to(coupon.expires_at + 1.day) do
      2.times do
        Marketing::Checkout.refund!(user: @user, number: "prior", refund: "cancel", outcome: "success",
          cents: 18_000, responsibility: :platform)
      end
      assert_equal "replaced", coupon.reload.state
      renewed = Coupon.where(replacement_for: coupon).sole
      assert_equal 7.days.from_now, renewed.expires_at
      assert_equal coupon.snapshot, renewed.snapshot
      assert_equal @user, renewed.user
    end
  end

  test "independent groups and returned ownership never mix with a single purchase" do
    @group.merge!("key" => @key, "reference" => "180")
    @input["groups"]["1"] = { "title" => "代办", "items" => [ @pickup.code ], "units" => "1", "reference" => "80" }
    Marketing::Configuration.save!(@plan, @input.merge("version" => @plan.lock_version.to_s), actor: @admin)
    card = buy
    pickup = (card.groups.keys - [ @key ]).sole
    assert_equal [ 2 ], PeizhenCheckout.cards(user: @user, service: @regular, at: @slot[:at]).pluck(:left)
    assert_empty PeizhenCheckout.cards(user: @other, service: @regular, at: @slot[:at])
    assert_raises(Marketing::Error) do
      Marketing::Passes.hold!(card: card, user: @user, number: "wrong", bucket: @key, item: @pickup.code, slot: @slot)
    end
    Marketing::Passes.hold!(card: card, user: @user, number: "one", bucket: @key, item: @regular.code, slot: @slot)
    assert_equal({ @key => 1, pickup => 1 }, card.reload.remaining)
    @regular.update!(rules: @regular.rules.merge("sale_closed" => true))
    assert_raises(Marketing::Denied) do
      PeizhenCheckout.preview(user: @user, app: @a, service: @regular.code, slot: @slot.merge(redemption: true), choice: "none")
    end
    assert_nil PeizhenCheckout.cards(user: @user, service: @special, at: @slot[:at]).sole[:error]
  end

  test "forecasts never publish and a positive but inadequate margin needs a new confirmation" do
    Setting.create!(key: "commission", settings: { "rate_bps" => 8000 })
    Setting.create!(key: "operations", settings: { "forecast" => {
      "reserve_cents" => 2000, "cost_cents" => 800, "travel_cents" => 500, "travel_minutes" => 30, "hourly_cents" => 7000 } })
    review = assert_raises(PeizhenForecast::Review) { PeizhenForecast.check!(@regular, @admin, nil) }
    regular, discounted, full = review.rows
    assert_equal [ 16_000, 3200, 6200, true ], regular.values_at(:fee, :remaining, :hourly, :low)
    assert_equal [ 17_100, 300, 1700, 0 ], discounted.values_at(:paid, :remaining, :gap, :subsidy)
    assert_equal [ 38_400, 4000 ], full.values_at(:fee, :subsidy)
    input = { name: @regular.name, category_id: @category.id, price: "200", state: "selling", sort: 0, duration: "120",
      location_type: "hospital", requires_presence: "1", no_skill_required: "1", reason: "调整价格", lock_version: @regular.lock_version.to_s }
    patch admins_service_path(@regular), params: { service: input, forecast_preview: "1" }
    assert_response :unprocessable_content
    token = css_select("input[name=subsidy_confirmation]").sole["value"]
    assert_no_difference("Log.where(action: 'service.save').count") do
      patch admins_service_path(@regular), params: { service: input.merge(price: "199"), subsidy_confirmation: token }
      assert_response :unprocessable_content
      assert_equal 20_000, @regular.reload.price
    end
    patch admins_service_path(@regular), params: { service: input, subsidy_confirmation: token }
    assert_response :see_other
    assert_equal @admin.id, Log.where(action: "service.save").last.details.dig("subsidy", "admin_id")
    @group["key"] = @key
    draft = @input.merge("version" => @plan.lock_version.to_s, "price" => "300")
    assert_raises(PeizhenForecast::Review) { Marketing::Configuration.save!(@plan, draft, actor: @admin, preview: true) }
    assert_equal 36_000, @plan.reload.terms["price"]
  end

  test "new accounts get a configured welcome coupon only on the first login" do
    coupon = issue("first.login")
    offer = coupon.marketing_offer
    offer.update!(terms: offer.terms.merge("channels" => [ "newcomer" ]))
    provider = Object.new
    def provider.identity(_app, _code) = Struct.new(:openid, :unionid).new("new-visit", nil)
    def provider.check_credentials!(_app, _confirmed) = true
    login = MiniProgramLogin.new(@a, provider: provider)
    assert_difference("Coupon.count") { 2.times { login.call("local") } }
    newcomer = UserApp.for_app(@a).find_by!(openid: "new-visit").user
    assert_equal "newcomer", Coupon.where(user: newcomer).sole.source
    assert_raises(Marketing::Denied) { Marketing::Coupons.issue!(offer: offer, user: @user, number: "claim", app: @a, source: "claim") }
  end

  private

  def service(name, price, category = @category)
    Service.create!(name: name, price: price, category: category, enabled: true, duration: 120,
      rules: { "no_skill_required" => true, "requires_presence" => true })
  end

  def issue(number, points: false, scope: "category")
    offer = MarketingOffer.new(kind: "coupon")
    Marketing::Configuration.save!(offer, { "version" => "0", "enabled" => "1", "name" => number, "stock" => "5",
      "per_user" => "3", "minimum" => "200", "discount" => "20", "period" => "days", "days" => 30, "scope" => scope,
      "points" => points ? "1" : "0", "category_id" => @parent.id, "plans" => [ @plan.id ], "reason" => "回访" }, actor: @admin)
    Marketing::Coupons.issue!(offer: offer, user: @user, number: number, app: @a, source: "claim")
  end

  def balance
    account = Points::Book.read(@user)
    [ account.balance, account.held, account.available ]
  end

  def progress = Memberships::Account.read(@user).progress

  def preview(service: @regular, user: @user, coupon: nil, choice: "member", points: true)
    PeizhenCheckout.preview(user: user, app: @b, service: service.code, slot: @slot,
      choice: coupon ? "coupon" : choice, coupon: coupon, use_points: points)
  end

  def confirm(number, expected = preview)
    PeizhenCheckout.confirm!(user: @user, app: @b, slot: @slot, expected: expected, number: number, deadline: 1.hour.from_now)
  end

  def settle(number, outcome, cents, time = nil)
    Marketing::Checkout.settle!(user: @user, number: number, outcome: outcome, cents: cents, paid_at: time || (Time.current if outcome == "paid"))
  end

  def buy(coupon: nil)
    args = { user: @user, offer: @plan, coupon: coupon }
    expected = Marketing::Passes.price(**args)
    purchase = Marketing::Passes.reserve!(**args, app: @b, number: "card", version: @plan.lock_version, expected: expected)
    Marketing::Passes.settle!(purchase: purchase, outcome: "paid", cents: expected["due"], paid_at: Time.current)
  end
end
