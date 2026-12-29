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

  test "prices share exact yuan rendering across the catalog, offer fields and checkout" do
    assert_nil Yuan.format(nil)
    assert_equal "0 元", Yuan.format(0)
    assert_equal "-0.01 元", Yuan.format(-1)
    assert_equal "99999999.99 元", Yuan.format(9_999_999_999)
    assert_equal "360", Marketing::Configuration.edit_fields(@plan)["price"]
    terms = Marketing::Configuration.edit_fields(issue("display").marketing_offer)
    assert_equal %w[200 20], terms.values_at("minimum", "discount")
    @regular.update!(price: 19_950, original_price: 24_000)
    assert_equal "199.5", @regular.yuan
    get admins_services_path
    assert_select "td[data-label='售价']", text: "199.5 元"
    get admins_service_path(@regular)
    assert_includes response.body, "199.5 元"
    get edit_admins_service_path(@regular)
    assert_select "input[name='service[price]'][value='199.5']"
    assert_select "input[name='service[original_price]'][value='240']"
    assert_equal 19_950, @regular.reload.price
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
    assert_equal "符合范围的售价还差 1 元", preview(coupon: coupon)["error"]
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

  test "a late withdrawal records just expiry and cannot touch the next gift" do
    card = buy
    offer = { card: card, user: @user, number: "first" }
    deadline = 1.hour.from_now.change(usec: 0)
    token = Marketing::Passes.gift!(**offer, deadline: deadline)
    gift = card.marketing_events.find_by!(action: "gift")
    expiry = PassGiftExpiryWorker.new
    travel_to deadline - 1.second
    expiry.perform(gift.id)
    Marketing::Passes.gift!(**offer, deadline: deadline)
    assert_equal deadline, card.reload.gift_until
    assert_equal "gifting", card.status
    travel_to deadline
    assert_equal "inactive", card.reload.status
    assert_raises(Marketing::Denied) { Marketing::Passes.receive!(token: token, user: @other) }
    2.times { assert_raises(Marketing::Denied) { Marketing::Passes.withdraw!(**offer) } }
    assert_nil card.reload.gift_key
    assert_nil card.gift_until
    assert_equal @user, card.holder
    assert_equal [ "gift", "gift_expired" ], card.marketing_events.where(number: "first").order(:id).pluck(:action)

    next_token = Marketing::Passes.gift!(**offer.merge(number: "second"), deadline: 1.hour.from_now)
    expiry.perform(gift.id)
    assert_raises(Marketing::Denied) { Marketing::Passes.withdraw!(**offer) }
    assert_equal "second", card.reload.gift_key
    Marketing::Passes.receive!(token: next_token, user: @other)
    assert_equal @other, card.reload.holder
    assert_equal 2, card.remaining.fetch(@key)
  end

  test "a delayed task cannot turn a successful withdrawal into an expiry or undo a re-gift" do
    card = buy
    deadline = 1.hour.from_now.change(usec: 0)
    offer = { card: card, user: @user, number: "first" }
    Marketing::Passes.gift!(**offer, deadline: deadline)
    gift = card.marketing_events.find_by!(action: "gift")
    travel_to deadline - 1.second
    result = Marketing::Passes.withdraw!(**offer)
    Marketing::Passes.gift!(**offer.merge(number: "second"), deadline: 1.hour.from_now)
    travel_to deadline
    assert_equal result, Marketing::Passes.withdraw!(**offer)
    PassGiftExpiryWorker.new.perform(gift.id)
    assert_equal "second", card.reload.gift_key
    assert_equal %w[gift withdraw], card.marketing_events.where(number: "first").order(:id).pluck(:action)
    travel 2.hours
    Marketing::Passes.gift!(**offer.merge(number: "third"), deadline: 1.hour.from_now)
    assert_equal %w[gift gift_expired], card.marketing_events.where(number: "second").order(:id).pluck(:action)
    assert_equal "third", card.reload.gift_key
  end

  test "expiry and its event commit together without reviving an overdue card" do
    card = buy
    deadline = 1.hour.from_now.change(usec: 0)
    card.update!(activate_by: deadline)
    offer = { card: card, user: @user, number: "last" }
    Marketing::Passes.gift!(**offer, deadline: deadline)
    gift = card.marketing_events.find_by!(action: "gift")
    travel_to deadline + 5.minutes
    callback = ->(event) { raise "audit" if event.action == "gift_expired" }
    begin
      MarketingEvent.set_callback(:create, :before, callback)
      assert_equal "audit", assert_raises(RuntimeError) { Marketing::Passes.withdraw!(**offer) }.message
      assert_equal "last", card.reload.gift_key
      assert_equal "expired", card.status
      assert_equal [ "gift" ], card.marketing_events.where(number: "last").pluck(:action)
    ensure
      MarketingEvent.skip_callback(:create, :before, callback)
    end
    2.times { PassGiftExpiryWorker.new.perform(gift.id) }
    event = card.marketing_events.where(action: "gift_expired").sole
    assert_equal gift.id, event.facts["gift_event_id"]
    assert_equal deadline, Time.iso8601(event.result.fetch("expired_at"))
    assert_equal Time.current, event.created_at
    assert_nil card.reload.gift_key
    assert_equal "expired", card.status
    assert Marketing::Passes.preview(card: card, user: @user, bucket: @key, item: @regular.code)
    assert_equal 0, card.pass_purchase.refunded
    assert_nil card.activated_at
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
      location_type: "hospital", requires_presence: "1", no_skill_required: "1", lock_version: @regular.lock_version.to_s }
    patch admins_service_path(@regular), params: { service: input, forecast_preview: "1" }
    assert_response :unprocessable_content
    assert_select "[data-forecast] tbody td", text: "160"
    assert_select "[data-forecast] tbody td", text: /\.00\z/, count: 0
    token = css_select("input[name=subsidy_confirmation]").sole["value"]
    assert_no_difference("Log.where(action: 'service.save').count") do
      patch admins_service_path(@regular), params: { service: input.merge(price: "199"), subsidy_confirmation: token }
      assert_response :unprocessable_content
      assert_equal 20_000, @regular.reload.price
    end
    assert_select "input[name='service[reason]'][required]"
    assert_no_difference("Log.where(action: 'service.save').count") do
      patch admins_service_path(@regular), params: { service: input.merge(reason: "  "), subsidy_confirmation: token }
      assert_response :unprocessable_content
      assert_select ".invalid-feedback", text: /补贴原因/
    end
    patch admins_service_path(@regular), params: { service: input.merge(reason: " 限期补贴 "), subsidy_confirmation: token }
    assert_equal "限期补贴", Log.where(action: "service.save").last.details["reason"]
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

  test "an issued coupon remains in the subsidy check after the activity stops and the service moves" do
    offer = issue("initial").marketing_offer
    offer.update!(terms: offer.terms.merge("discount" => 18_000))
    coupon = Marketing::Coupons.issue!(offer: offer, user: @user, number: "high", app: @a, source: "claim")
    offer.update!(enabled: false)
    Setting.create!(key: "commission", settings: { "rate_bps" => 5000 })
    Setting.create!(key: "operations", settings: { "forecast" => { "reserve_cents" => 1000, "cost_cents" => 500 } })
    input = service_input.merge(price: "201", category_id: @pickup.category_id)
    patch admins_service_path(@regular), params: { service: input }
    assert_response :unprocessable_content
    assert_equal 20_000, @regular.reload.price
    token = css_select("input[name=subsidy_confirmation]").sole["value"]
    patch admins_service_path(@regular), params: { service: input.merge(reason: "老券补贴"), subsidy_confirmation: token }
    assert_response :see_other
    assert_equal 2100, preview(coupon: coupon)["payable"]
    row = Log.where(action: "service.save").last.details.dig("subsidy", "estimates").first
    assert_equal [ 2100, 10_050, -8450, 8450, 9450 ], row.values_at("paid", "fee", "remaining", "subsidy", "gap")
    expiry = coupon.reload.expires_at
    travel_to(expiry - 1.second, with_usec: true) { assert_equal 2100, PeizhenForecast.new({}).estimate(@regular.reload)[1][:paid] }
    travel_to(expiry, with_usec: true) { assert_equal 17_190, PeizhenForecast.new({}).estimate(@regular)[1][:paid] }
  end

  test "forecast excludes closed and exhausted terms but includes the actual issued plan coupon" do
    offer = issue("only").marketing_offer
    offer.update!(stock: 1, terms: offer.terms.merge("discount" => 18_000))
    assert_equal 17_100, PeizhenForecast.new({}).estimate(@regular)[1][:paid]
    offer.update!(stock: nil, terms: offer.terms.merge("claim_until" => 1.day.ago.iso8601))
    assert_equal 17_100, PeizhenForecast.new({}).estimate(@regular)[1][:paid]
    plan_coupon = issue("plan", scope: "plans")
    plan_coupon.marketing_offer.update!(enabled: false)
    assert_equal 34_000, PeizhenForecast.new({}).estimate(@plan).sole[:paid]
  end

  test "duration changes require resolving plans and existing cards but unrelated services remain editable" do
    patch admins_service_path(@regular), params: { service: service_input.merge(duration: "150") }
    assert_response :unprocessable_content
    assert_equal 120, @regular.reload.duration
    card = buy
    @plan.update!(enabled: false)
    patch admins_service_path(@regular), params: { service: service_input.merge(duration: "150") }
    assert_response :unprocessable_content
    assert_nil Marketing::Passes.preview(card: card, user: @user, bucket: @key, item: @regular.code)
    patch admins_service_path(@pickup), params: { service: service_input(@pickup).merge(duration: "150") }
    assert_response :see_other
    assert_equal 150, @pickup.reload.duration
  end

  test "unlimited coupon fields stay optional independently and the remaining limit is enforced" do
    get new_admins_offer_path("coupon")
    assert_select "#offer_stock[required], #offer_per_user[required], label.required[for=offer_stock]", count: 0
    input = { name: "常规券", version: "0", reason: "服务回访", stock: "", per_user: "1", discount: "10",
      minimum: "", scope: "all", period: "days", days: 7, enabled: "1", channels: [ "claim" ] }
    post admins_offers_path("coupon"), params: { offer: input }
    assert_response :see_other
    offer = MarketingOffer.where(kind: "coupon").sole
    assert_nil offer.stock
    grant = ->(user, n) { Marketing::Coupons.issue!(offer: offer, user: user, number: n, source: "claim", app: @b) }
    grant.call(@user, "first")
    assert_raises(Marketing::Error) { grant.call(@user, "dup") }
    grant.call(@other, "second")
    patch admins_offer_path("coupon", offer), params: { offer: input.merge(stock: "3", per_user: "", version: offer.reload.lock_version) }
    assert_response :see_other
    assert_nil offer.reload.per_user
    grant.call(@user, "third")
    assert_raises(Marketing::Error) { grant.call(@other, "full") }
    assert_equal 3, offer.allocations.count
    post admins_offers_path("coupon"), params: { offer: input.merge(stock: "0") }
    assert_response :unprocessable_content
  end

  test "reissue setting has its own value, version and log and is used once on a platform refund" do
    path = admins_marketing_settings_path("coupon")
    Setting.create!(key: "marketing", settings: { "expired_point_days" => 12 })
    get path
    assert_select "#defaults_points_1[checked] + label", text: "允许同用"
    assert_select "#defaults_points_0 + label", text: "不可同用"
    assert_select "#defaults_reissue_days[value='7']"
    args = { version: "0", days: "30", reissue_days: "14" }
    patch path, params: { defaults: args.merge(reissue_days: "0", points: "0") }
    assert_response :unprocessable_content
    assert_select "#defaults_points_0[checked]"
    patch path, params: { defaults: args }
    assert_response :see_other
    patch path, params: { defaults: args.merge(reissue_days: "99") }
    assert_response :unprocessable_content
    assert_equal [ 12, 14 ], Setting.find_by!(key: "marketing").settings.values_at("expired_point_days", "reissue_days")
    assert_equal "7 → 14", OperationLogDetails.for(Log.where(action: "coupon.configure").sole).rows["补发券有效期（天）"]
    get path
    assert_select "#defaults_reissue_days[value='14']"
    coupon = issue("reissue")
    confirm("original", preview(coupon: coupon))
    settle("original", "paid", 18_000)
    travel_to(coupon.expires_at + 1.day) do
      2.times do
        Marketing::Checkout.refund!(user: @user, number: "original", refund: "cancel", outcome: "success",
          cents: 18_000, responsibility: :platform)
      end
      assert_equal 14.days.from_now, Coupon.where(replacement_for: coupon).sole.expires_at
    end
  end

  test "extension is scoped to the purchase and logs both deadlines without changing remaining uses" do
    card = buy
    entry = Marketing::Passes.hold!(card: card, user: @user, bucket: @key, item: @regular.code, number: "visit", slot: @slot)
    Marketing::Passes.use!(entry: entry, outcome: "confirmed", at: Time.current)
    before = card.reload.expires_at
    args = { card: card, user: @user, actor: @admin, number: "later", reason: "延期", until_time: before + 10.days }
    2.times { Marketing::Passes.extend!(**args) }
    log = Log.where(action: "plan.extend").sole
    assert_equal before, Time.iso8601(log.details.dig("before", "expires_at"))
    assert_equal card.reload.expires_at, Time.iso8601(log.details.dig("after", "expires_at"))
    assert_equal 1, card.remaining[@key]
    get admins_benefit_path("plan", card.pass_purchase)
    assert_select "#events button[aria-label=查看延期前后的时间]" do |buttons|
      assert_match(/使用到期时间.*→/, buttons.first["title"])
    end
    grant = Setting.find_by!(key: "admin_user_access:#{@admin.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @a.id ]))
    assert_raises(Marketing::Denied) { Marketing::Passes.extend!(**args.merge(number: "again", until_time: before + 15.days)) }
    assert_equal before + 10.days, card.reload.expires_at
  end

  test "a transferred card cannot be frozen for refund without authorized review" do
    card = buy
    token = Marketing::Passes.gift!(card: card, user: @user, number: "transfer", deadline: 1.hour.from_now)
    Marketing::Passes.receive!(token: token, user: @other)
    args = { user: @user, card: card.reload, number: "review", bucket: @key, units: 2, cents: 36_000 }
    assert_raises(Marketing::Denied) { Marketing::Passes.request_refund!(**args) }
    assert_equal 2, card.reload.remaining[@key]
    assert_empty card.pass_entries
    entry = Marketing::Passes.request_refund!(**args, actor: @admin, reason: "双方已确认退款方案")
    assert_equal 0, card.reload.remaining[@key]
    Marketing::Passes.resolve_refund!(entry: entry, outcome: "failed", cents: 0)
    assert_equal 2, card.reload.remaining[@key]
    assert_equal @other, card.holder
  end

  test "preview and pass reservation use the verified buyer even when the staffing input names another account" do
    area = Hospital.find(@slot[:hospital_id]).area
    person = Taker.create!(area: area, user: @user, status: 1, nickname: "小严", name: "严森", phone: "13900001234")
    slot = @slot.merge(staff: { taker_id: person.id, buyer_id: @other.id, orders: [] })
    error = assert_raises(Catalog::Error) do
      PeizhenCheckout.preview(user: @user, app: @b, service: @regular.code, slot: slot, choice: "none")
    end
    assert_match(/下单用户与服务人员是同一人/, error.message)
    card = buy
    assert_no_difference("PassEntry.count") do
      error = assert_raises(Catalog::Error) do
        Marketing::Passes.hold!(card: card, user: @user, bucket: @key, item: @regular.code, number: "same-user", slot: slot)
      end
      assert_match(/下单用户与服务人员是同一人/, error.message)
    end
  end

  test "a named taker uses live service ids for hold and redemption, with no other appointments in the ledger" do
    @regular.update!(rules: @regular.rules.merge("manual_approval_required" => true))
    area = Hospital.find(@slot[:hospital_id]).area
    weekly = (1..7).to_h { |n| [ n.to_s, [ { start: "00:00", end: "24:00" } ] ] }
    person = Taker.create!(area: area, user: @other, status: 1, nickname: "小严", name: "严森",
      phone: "13900001234", profile: { schedule: { weekly: weekly } })
    card = buy
    staff = { taker_id: person.id, orders: [], approved: [ @regular.code ], available: true }
    reserve = -> { Marketing::Passes.hold!(card: card, user: @user, bucket: @key, item: @regular.code,
      number: "named", slot: @slot.merge(staff: staff)) }
    assert_raises(Catalog::Error) { reserve.call }
    person.update!(audit: { approved_service_ids: [ @regular.id ] })
    entry = reserve.call
    event = MarketingEvent.find_by!(pass_entry: entry, action: "hold")
    assert_equal({ "taker_id" => person.id }, event.facts.dig("slot", "staff"))
    travel_to(@slot[:at]) do
      start = -> { Marketing::Passes.use!(entry: entry, outcome: "confirmed", at: Time.current, staff: staff) }
      assert_raises(Catalog::Error) do
        Marketing::Passes.use!(entry: entry, outcome: "confirmed", at: Time.current, staff: staff.merge(taker_id: person.id + 1))
      end
      person.update!(audit: { blocked_service_ids: [ @regular.id ] })
      assert_raises(Catalog::Error) { start.call }
      assert_equal "held", entry.reload.state
      person.update!(status: 4, profile: { preferences: { excluded_service_ids: [ @regular.id ] } },
        audit: { approved_service_ids: [ @regular.id ] })
      start.call
      assert_equal "confirmed", entry.reload.state
    end
  end

  test "start requires current staff matching the selected skill through the entire appointment" do
    first = Skill.create!(kind: 2, name: "资质甲", rules: { "expiry_required" => true })
    alt = Skill.create!(kind: 2, name: "资质乙")
    ServiceSkill.replace!(@regular, [ [ first.id, alt.id ] ])
    @regular.update!(rules: @regular.rules.merge("no_skill_required" => false))
    card = buy
    staff = { skill_ids: [ first.id ], available: true, expires: { first.id => @slot[:at] + 2.hours } }
    entry = Marketing::Passes.hold!(card: card, user: @user, bucket: @key, item: @regular.code, number: "occupied",
      slot: @slot.merge(staff: staff, selected_skill_ids: [ first.id ]))
    travel_to(@slot[:at]) do
      start = ->(current) { Marketing::Passes.use!(entry: entry, outcome: "confirmed", at: Time.current, staff: current) }
      assert_raises(Catalog::Error) { start.call(nil) }
      assert_raises(Catalog::Error) { start.call(staff.merge(skill_ids: [ alt.id ])) }
      assert_raises(Catalog::Error) { start.call(staff.merge(expires: { first.id => Time.current + 119.minutes })) }
      first.update!(enabled: false)
      assert_raises(Catalog::Error) { start.call(staff) }
      assert_equal "held", entry.reload.state
      assert_nil card.reload.activated_at
      first.update!(enabled: true)
      2.times { start.call(staff) }
      assert_equal "confirmed", entry.reload.state
      assert_equal 1, card.reload.remaining[@key]
    end
  end

  test "payment time governs settlement with and without points and the commission snapshot stays fixed" do
    freeze_time do
      policy = Setting.create!(key: "commission", settings: { "rate_bps" => 6000 })
      coupon = issue("late")
      event = confirm("late", preview(coupon: coupon))
      point_coupon = issue("stack", points: true)
      confirm("with_points", preview(coupon: point_coupon))
      policy.update!(settings: { "rate_bps" => 8000 })
      assert_equal 6000, event.reload.result.dig("service", "commission", "rate_bps")
      started = Time.current
      travel_to(started + 2.hours)
      assert_raises(Marketing::Pending) { settle("late", "paid", 18_000, started + 61.minutes) }
      assert_raises(Marketing::Pending) { settle("with_points", "paid", 16_200, started + 61.minutes) }
      assert_equal [ "held", "held" ], [ coupon.reload.state, point_coupon.reload.state ]
      assert_equal [ 3000, 1800, 1200 ], balance
      settle("late", "paid", 18_000, started + 60.minutes)
      settle("with_points", "paid", 16_200, started + 59.minutes)
      assert_equal [ "used", "used" ], [ coupon.reload.state, point_coupon.reload.state ]
      assert_equal [ 1200, 0, 1200 ], balance
    end
  end

  test "a reserved purchase protects the old duration and an overdue payment keeps stock for reconciliation" do
    freeze_time do
      request = { user: @user, offer: @plan }
      order = Marketing::Passes.reserve!(**request, app: @a, version: @plan.lock_version, number: "delayed",
        deadline: 15.minutes.from_now, expected: Marketing::Passes.price(**request))
      @plan.update!(enabled: false)
      input = service_input.merge(duration: "150")
      patch admins_service_path(@regular), params: { service: input }
      assert_response :unprocessable_content
      travel 30.minutes
      assert_raises(Marketing::Pending) do
        Marketing::Passes.settle!(purchase: order, outcome: "paid", cents: 36_000, paid_at: 10.minutes.ago)
      end
      assert_equal "reserved", order.reload.state
      assert_nil order.pass_card
      assert_equal 1, @plan.allocations.count
      assert_equal [ 3000, 0, 3000 ], balance
    end
  end

  test "a paused coupon module preserves the hold until recovery and releases only once" do
    coupon = issue("held")
    confirm("held", preview(coupon: coupon))
    prior = Marketing.coupons
    begin
      Marketing.coupons = nil
      assert_raises(Marketing::Denied) { settle("held", "closed", 0) }
      assert_equal "held", coupon.reload.state
    ensure
      Marketing.coupons = prior
    end
    2.times { settle("held", "closed", 0) }
    assert_equal "available", coupon.reload.state
    assert_equal 1, MarketingEvent.where(kind: "checkout", number: "held", action: "settle").count
  end

  test "ordinary forms and marketing defaults do not request reasons" do
    [ new_admins_category_path(kind: "service"), new_admins_category_path(kind: "plan"), new_admins_service_path,
      new_admins_membership_level_path, admins_membership_levels_path, new_admins_offer_path("coupon"), new_admins_offer_path("plan"),
      admins_point_settings_path, admins_membership_settings_path, admins_marketing_settings_path("coupon"), admins_marketing_settings_path("plan") ].each do |path|
      get path
      assert_response :success
      assert_select "[name$='[reason]']", count: 0
    end
    patch admins_point_settings_path, params: { point_settings: { valid_days: "60", revision: Points::Settings.current.revision } }
    assert_response :see_other
    assert_not Log.where(action: "points.configure").last.details.key?("reason")
    patch admins_membership_settings_path, params: { membership: { version: "1", basis: "count", mode: "difference" } }
    assert_response :see_other
    %w[coupon plan].each do |kind|
      patch admins_marketing_settings_path(kind), params: { defaults: { days: "30", reissue_days: "14", gift_hours: "24", version: "0" } }
      assert_response :see_other
    end
  end

  test "category audit is automatic except for archive transitions" do
    input = { name: "取药服务", sort_order: "0", state: "active", lock_version: "0" }
    post admins_categories_path(kind: "service"), params: { category: input }
    assert_response :see_other
    record = Category.find_by!(name: input[:name])
    logs = Log.where(action: "category.save", target_id: record.id)
    assert_not logs.sole.details.key?("reason")
    assert_equal "[FILTERED]", logs.sole.details.dig("after", "state")
    assert_equal record.lock_version, logs.sole.details["version"]
    %w[archived disabled].each do |state|
      input.merge!(state: state, lock_version: record.reload.lock_version.to_s)
      assert_no_difference("logs.count") do
        patch admins_category_path(record), params: { category: input }
        assert_response :unprocessable_content
        assert_not_equal state, record.reload.state
      end
      patch admins_category_path(record), params: { category: input.merge(archive_reason: "业务调整") }
      assert_response :see_other
      assert_equal "业务调整", logs.last.details["reason"]
      assert_equal state, record.reload.state
    end
  end

  test "category status keeps list context, private notes, version and archive safeguards" do
    input = { name: "上门套餐", state: "active", sort_order: "0", note: "  仅供运营核对  ", description: "公开简介", lock_version: "0" }
    post admins_categories_path(kind: "plan"), params: { category: input }
    row = Category.find_by!(name: input[:name])
    assert_equal "仅供运营核对", row.note
    get edit_admins_category_path(row)
    assert_select ".card-header #category_state", count: 0
    assert_select ".card-body #category_state input[type=radio]", count: 3
    assert_select "#category_note[value=?]", row.note
    filter = { kind: "plan", q: "上门", page: "2" }
    get admins_categories_path(filter)
    assert_select ".marketing-status .badge", text: "启用"
    assert_select ".marketing-status button, .marketing-status form", count: 0
    assert_equal %w[编辑 停用 归档], css_select(".marketing-actions .btn").map { |b| b.text.strip }
    assert_select ".marketing-actions form input[name='category[state]'][value=disabled]"
    assert_select ".marketing-actions .btn svg", count: 3
    assert_includes response.body, "公开简介"
    assert_not_includes response.body, row.note
    path = status_admins_category_path(row, filter)
    logs = Log.where(action: "category.save", target_id: row.id)
    switch = ->(state, **fields) do
      patch path, params: { category: { state: state, lock_version: row.reload.lock_version.to_s }.merge(fields) }
      assert_redirected_to admins_categories_path(filter)
    end
    switch.call("disabled", name: "误改", note: "误改")
    assert_equal [ "disabled", "上门套餐", "仅供运营核对" ], row.reload.values_at(:state, :name, :note)
    assert_equal "启用 → 停用", OperationLogDetails.for(logs.last).rows["状态"]
    get admins_categories_path(filter)
    assert_select ".marketing-status .badge", text: "停用"
    assert_equal %w[编辑 启用 归档], css_select(".marketing-actions .btn").map { |b| b.text.strip }
    assert_select ".marketing-actions form input[name='category[state]'][value=active]"
    assert_not logs.last.details.key?("reason")
    assert_no_difference("logs.count") do
      switch.call("active", lock_version: "0")
      switch.call("archived", archive_reason: " ")
      switch.call("invalid")
    end
    switch.call("archived", archive_reason: "方案已结束")
    assert_equal "archived", row.reload.state
    assert_equal "方案已结束", logs.last.details["reason"]
    get admins_categories_path(filter)
    assert_select ".marketing-status .badge", text: "归档"
    assert_equal %w[编辑 恢复], css_select(".marketing-actions .btn").map { |b| b.text.strip }
    assert_select ".marketing-actions form", count: 0
    assert_no_difference("logs.count") do
      switch.call("active", archive_reason: "恢复")
      switch.call("disabled")
    end
    switch.call("disabled", archive_reason: "重新使用")
    assert_equal "disabled", row.reload.state
    switch.call("active")
    assert row.reload.active?
    patch admins_category_path(row), params: { category: { note: "长" * 301, lock_version: row.lock_version.to_s } }
    assert_response :unprocessable_content
    assert_equal "仅供运营核对", row.reload.note
    patch admins_category_path(row), params: { category: { note: "", lock_version: row.lock_version.to_s } }
    assert_nil row.reload.note
  end

  test "list status cannot bypass category dependencies and read-only roles" do
    [ @parent, @category ].each do |row|
      patch status_admins_category_path(row), params: { category: { state: "disabled", lock_version: row.lock_version.to_s } }
      assert flash[:alert].present?
      assert row.reload.active?
    end
    sign_in create_authorized_admin!(username: "reader", role: "customer_service")
    get admins_categories_path(kind: "service")
    assert_response :success
    assert_select ".marketing-status .badge", minimum: 1
    assert_select ".marketing-status button, .marketing-actions", count: 0
    assert_select "input[name='category[archive_reason]']", count: 0
    patch status_admins_category_path(@category), params: { category: { state: "disabled", lock_version: "0" } }
    assert_response :forbidden
  end

  test "service pause does not request a reason but archive and restore do" do
    path = admins_service_path(@pickup)
    patch path, params: { service: service_input(@pickup).merge(state: "paused") }
    assert_response :see_other
    logs = Log.where(action: "service.save", target_id: @pickup.id)
    assert_not logs.sole.details.key?("reason")
    %w[archived paused].each do |state|
      input = service_input(@pickup.reload).merge(state: state)
      assert_no_difference("logs.count") do
        patch path, params: { service: input }
        assert_response :unprocessable_content
        assert_not_equal state, @pickup.reload.state
      end
      patch path, params: { service: input.merge(archive_reason: "服务调整") }
      assert_response :see_other
      assert_equal "服务调整", logs.last.details["reason"]
      assert_equal state, @pickup.reload.state
    end
  end

  test "switching coupon validity keeps the other inputs out of issued rights, including across quick status changes" do
    coupon = issue("coupon-period")
    previous = coupon.snapshot
    offer = coupon.marketing_offer
    first = Date.current.iso8601
    last = (Date.current + 7.days).iso8601
    input = Marketing::Configuration.edit_fields(offer).merge("period" => "fixed", "start" => first, "finish" => last)
    Marketing::Configuration.save!(offer, input.except("days"), actor: @admin)
    assert_equal 30, offer.terms.dig("inactive", "days")
    assert_nil offer.snapshot["days"]
    assert_nil offer.snapshot["inactive"]

    input = Marketing::Configuration.edit_fields(offer.reload).merge("period" => "days", "days" => "40")
    Marketing::Configuration.save!(offer, input.except("start", "finish"), actor: @admin)
    %w[0 1].each do |flag|
      Marketing::Configuration.status!(offer, { "version" => offer.reload.lock_version.to_s, "enabled" => flag }, actor: @admin)
    end
    assert_equal [ first, last ], offer.reload.terms.fetch("inactive").values_at("start", "finish")
    assert_equal [ 40, nil, nil, nil ], offer.snapshot.values_at("days", "start", "end", "inactive")
    assert_equal previous, coupon.reload.snapshot
  end

  test "disabled plan defaults survive editing and status switches but never enter a purchase" do
    @group.merge!("key" => @key, "reference" => "180")
    Marketing::Configuration.save!(@plan, @input.merge("version" => @plan.lock_version.to_s,
      "unequal" => "1", "activate_days" => "15"), actor: @admin)
    @group.delete("reference")
    input = @input.merge("version" => @plan.lock_version.to_s, "activation" => "purchase", "gift" => "0", "unequal" => "0")
    Marketing::Configuration.save!(@plan, input, actor: @admin)
    quote = Marketing::Passes.price(offer: @plan.reload, user: @user)
    assert_nil quote["inactive"]
    assert_nil quote["activate_days"]
    assert_not quote["gift"]
    assert_nil quote.dig("groups", @key, "reference_cents")
    %w[0 1].each do |flag|
      Marketing::Configuration.status!(@plan, { "version" => @plan.reload.lock_version.to_s, "enabled" => flag }, actor: @admin)
    end
    get edit_admins_offer_path("plan", @plan)
    assert_select "#offer_gift[checked]"
    assert_select "#offer_activate_days[value='15']"
    assert_select "#reference-0[value='180']"
    assert_equal 18_000, @plan.reload.terms.dig("inactive", "references", @key)
  end

  test "missing disabled inputs keep service offsets and zero caps across failed validation and unrelated edits" do
    url = admins_service_path(@pickup)
    patch url, params: { service: service_input(@pickup).merge(redeem: "1", cap: "0", per_yuan: "210", reward: "0") }
    assert_response :see_other
    input = service_input(@pickup.reload).merge(redeem: "0", reward: "1")
    patch url, params: { service: input.merge(name: "") }
    assert_response :unprocessable_content
    assert_select "#service_cap[value='0']"
    assert_select "#service_per_yuan[value='210']"
    patch url, params: { service: input }
    assert_response :see_other
    assert_equal [ false, 0, 210, 1 ], @pickup.reload.points_rule.values_at("redeem", "cap", "per_yuan", "reward")
    assert_equal [ 0, 0 ], PeizhenMarketing.convert(@pickup.points_rule, 10_000, 5000)
    get admins_operation_log_path(Log.where(action: "service.save", target_type: "Service", target_id: @pickup.id).last)
    assert_select "table[aria-label='服务变更'] td", text: "允许积分抵扣"
    assert_select "details summary", text: /未变更的条件/
    assert_not_includes response.body, "no_skill_required"
  end

  test "offer list switches preserve rules and issued rights and reject stale writes" do
    coupon = issue("festival-sale")
    snapshot = coupon.snapshot
    [ coupon.marketing_offer, @plan ].each do |offer|
      context = { q: offer.name, status: "active" }
      get admins_offers_path(offer.kind, context)
      assert_select "#status_marketing_offer_#{offer.id} button", text: "停用"
      url = status_admins_offer_path(offer.kind, offer, context)
      version = offer.lock_version
      prior = offer.attributes.except("enabled", "updated_at", "lock_version")
      patch url, params: { offer: { version: version, enabled: "0", stock: "1", name: "不可修改" } }
      assert_redirected_to admins_offers_path(offer.kind, context)
      assert_not offer.reload.enabled?
      assert_equal prior, offer.attributes.except("enabled", "updated_at", "lock_version")
      get admins_offers_path(offer.kind)
      assert_select "#status_marketing_offer_#{offer.id} button", text: "启用"
      assert_no_difference("Log.count") do
        patch url, params: { offer: { version: version, enabled: "1" } }
        patch url, params: { offer: { version: offer.lock_version, enabled: "bad" } }
      end
      assert_not offer.reload.enabled?
      patch url, params: { offer: { version: offer.lock_version, enabled: "1" } }
      assert offer.reload.enabled?, flash[:alert]
      assert_equal prior, offer.attributes.except("enabled", "updated_at", "lock_version")
      assert_equal true, Log.where(target_id: offer.id, target_type: "MarketingOffer", action: "#{offer.kind}.manage").last.details.dig("after", "enabled")
    end
    assert_equal snapshot, coupon.reload.snapshot
  end

  test "enabling from list still requires subsidy review or a fresh edit for changed services" do
    @plan.update!(enabled: false)
    url = status_admins_offer_path("plan", @plan)
    input = { offer: { version: @plan.lock_version, enabled: "1" } }
    Setting.create!(key: "commission", settings: { "rate_bps" => 8000 })
    Setting.create!(key: "operations", settings: { "forecast" => { "reserve_cents" => 500_000, "cost_cents" => 500 } })
    patch url, params: input
    assert_response :unprocessable_content
    assert_select "input[name=subsidy_confirmation]"
    assert_select "#offer_enabled_1[checked]"
    assert_not @plan.reload.enabled?
    @regular.update!(name: "常规门诊陪诊")
    patch url, params: input
    assert_redirected_to admins_offers_path("plan")
    assert_match(/请编辑/, flash[:alert])
    assert_not @plan.reload.enabled?
    sign_in create_authorized_admin!(username: "help_desk", role: "customer_service")
    patch url, params: input
    assert_response :forbidden
  end

  test "service forms share section cards and keep separate disclosures on errors" do
    [ new_admins_service_path, edit_admins_service_path(@regular) ].each do |url|
      get url
      assert_response :success
      editing = url == edit_admins_service_path(@regular)
      assert_select "form[data-admin-form].gap-3" do
        assert_equal %w[服务信息 预约条件 服务佣金 积分规则 介绍与须知],
          css_select("section.card > .card-header h2").map { |heading| heading.text.strip }
        assert_select "section.card > .card-header.border-top", count: 0
        assert_select "button[aria-controls=service-content][aria-expanded=false]"
        assert_select "#service-content.collapse:not(.show) #service_intro"
        assert_select "button[aria-controls=service-points]", count: 1
        assert_select "#service-points.collapse #service_reward"
        assert_select ".row > .col-md-3 #service_sort"
        assert_select ".row > .col-md-3 #service_position"
        assert_select ".row > .col-md-6 #service_note"
        assert_select ".row > .col-md #service_commission_mode"
        assert_select ".row > .col-md #service_overtime_rate"
        assert_select ".row > [data-commission-input][hidden]", count: 2
      end

      attrs = { name: "复诊全程陪同", intro: "陪同取号与复诊", notice: "请带好上次病历", reward: "2",
        price: "0", category_id: @category.id, lock_version: @regular.lock_version, state: "selling",
        commission_revision: css_select("#service_commission_revision").sole["value"], commission_mode: "inherit" }
      assert_no_difference "Service.count" do
        if editing
          patch admins_service_path(@regular), params: { service: attrs }
        else
          post admins_services_path, params: { service: attrs }
        end
      end
      assert_response :unprocessable_content
      assert_select "#service-content.show #service_intro", text: attrs[:intro]
      assert_select "#service-content.show #service_notice", text: attrs[:notice]
      assert_select "#service-points.show #service_reward[value='2']"
    end
  end

  test "service form keeps recommendation in the body and supports extra groups" do
    [ new_admins_service_path, edit_admins_service_path(@regular) ].each do |url|
      get url
      assert_response :success
      assert_select ".card-header #service_recommend", count: 0
      assert_select ".card-body #service_recommend[role=radiogroup] input[type=radio]", count: 2
      assert_select "[data-skill-rows] select[multiple]", count: 2
      assert_select "[data-extra-group][hidden] [data-add-skill]", text: /新增条件组/
    end
  end

  test "service quote uses the shared calendar, keeps context and compares valid user benefits" do
    issue("visit-coupon")
    url = admins_service_path(@regular)
    input = { date: @slot[:at].to_date.iso8601, time: "13:30", hospital_id: @slot[:hospital_id] }
    assert_no_difference [ "PointOperation.count", "PassEntry.count", "Coupon.count" ] do
      get url, params: { estimate: input.merge(user_no: @user.user_no, app_id: @a.id), skill_id: 7, related: 2, page: 3 }
    end
    assert_response :success
    assert_select "form[action=?]", "#{url}#estimate-result" do
      assert_select "input[name=skill_id][value='7']"
      assert_select "input[name=related][value='2']"
      assert_select "#estimate_date[data-admin-date-input][value=?]", input[:date]
      assert_select "[data-admin-time-field] #estimate_time[required][name='estimate[time]'][value='13:30']"
      assert_select "#estimate_time_picker [data-time-column]", count: 2
      assert_select "#estimate_time_picker [data-time-apply][type=button]", text: "确定"
      assert_select "#estimate_user_no[data-estimate-users] option[selected]", text: /一禾/
      assert_select "#estimate_app_id option[selected][value=?]", @a.id.to_s
    end
    assert_select ".admin-detail-field dt", text: "所属分类"
    assert_select ".admin-detail-field dd", text: @regular.code
    assert_select "#estimate-result .alert-success"
    assert_select "main .container-xl > section.card > .card-header.border-top", count: 0
    %w[预约资料 技能与资质 适用权益].each do |heading|
      assert_select "main .container-xl > section.card.mb-3 > .card-header h2", text: heading
    end
    assert_select "main .container-xl > section.card.mt-3 > .card-header h2", text: /实付对比.*一禾/
    assert_select "form[action=?] .card-header h2", "#{url}#estimate-result", text: "预约与价格试算"
    assert_select "table.table-mobile-md tr.flex-wrap", minimum: 1 do
      assert_select "td[data-label='方案'] [data-list-text]", text: /visit-coupon/
      assert_select "td[data-label='实付（元）'].fw-bold", minimum: 1
    end
    assert_select ".divide-y", text: /会员.*银卡.*优惠券.*visit-coupon.*套餐.*门诊陪诊双次卡/m

    get url, params: { estimate: input.merge(date: "2026-02-30") }
    assert_select "#estimate-result [role=alert]", text: /核对预约日期/
    get url, params: { estimate: input.merge(user_no: @user.user_no, app_id: 0) }
    assert_select "#estimate-result .alert-danger", text: /来源应用/
    assert_select ".alert-success", count: 0
    get url, params: { estimate: { at: @slot[:at].iso8601, hospital_id: @slot[:hospital_id] } }
    assert_select "#estimate-result .alert-success"
    assert_select "#estimate_date[value=?]", input[:date]
  end

  test "estimate lookup restricts identities, limits results and forbids read-only access" do
    url = estimate_users_admins_service_path(@regular)
    get url, params: { q: "一禾" }
    assert_response :success
    match = response.parsed_body.sole
    assert_equal %w[apps text value], match.keys.sort
    assert_equal @user.user_no, match["value"]
    assert_equal [ @a.id, @b.id ].sort, match["apps"].sort
    UserApp.for_app(@b).find_by!(user: @user).update!(status: "disabled")
    get url, params: { q: @user.user_no }
    assert_equal [ @a.id ], response.parsed_body.sole["apps"]
    get admins_service_path(@regular), params: { estimate: @slot.merge(at: @slot[:at].iso8601, app_id: @b.id, user_no: @user.user_no) }
    assert_select "#estimate-result .alert-danger"
    @user.update!(status: "disabled")
    get url
    assert_equal [ @other.user_no ], response.parsed_body.pluck("value")
    41.times do |i|
      user = User.create!(platform: "wechat", nickname: "试算客户#{i}")
      UserApp.create!(app: @a, user: user, openid: "uid-#{user.id}")
    end
    get url
    assert_equal 40, response.parsed_body.size
    get url, params: { q: @other.user_no }
    assert_equal @other.user_no, response.parsed_body.sole["value"]
    sign_in create_authorized_admin!(username: "trial_reader", role: "customer_service")
    get url
    assert_response :forbidden
    get admins_service_path(@regular)
    assert_select "[data-estimate-users]", count: 0
    get admins_service_path(@regular), params: { estimate: @slot.merge(at: @slot[:at].iso8601, user_no: @other.user_no, app_id: @a.id) }
    assert_response :forbidden
  end

  private

  def service_input(row = @regular)
    { name: row.name, category_id: row.category_id, price: row.yuan, state: "selling", sort: 0, duration: "120",
      location_type: "hospital", requires_presence: "1", no_skill_required: "1", lock_version: row.lock_version.to_s }
  end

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
