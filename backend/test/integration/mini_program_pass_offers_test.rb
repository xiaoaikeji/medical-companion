require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPassOffersTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @buyer, @other = %w[嘉禾 向南].map { |name| User.create!(platform: "wechat", nickname: name) }
    @program, @second = %w[city care].map do |code|
      app = App.create!(provider: "wechat", appid: code, status: "active")
      [ @buyer, @other ].each { |user| UserApp.create!(app: app, user: user, openid: SecureRandom.hex) }
      app
    end
    @auth = auth(@buyer, @program)
    @area = Area.create!(src: "local", src_id: 9130, fullname: "杭州市", name: "杭州", enabled: true)
    @category = Category.create!(name: "门诊陪诊", kind: "service")
    @regular = service("门诊全程陪诊", 29_800, 240)
    @special = service("复诊陪同", 19_800, 120)
    @plan = plan
  end

  test "a published package exposes only the actual services and shared duration agreements" do
    admin = create_authorized_admin!(username: "city_manager", role: "operator")
    @plan.update!(enabled: false)
    @plan = MarketingOffer.new(kind: "plan")
    groups = {
      "0" => { "title" => "门诊", "items" => [ @regular.code ], "units" => "2", "minutes" => "240", "reference" => "285" },
      "1" => { "title" => "陪诊任选", "items" => [ @regular.code, @special.code ], "units" => "3", "reference" => "160" }
    }
    Marketing::Configuration.save!(@plan, { "name" => "安心陪诊组合卡", "version" => "0", "enabled" => "1", "activation" => "first",
      "gift" => "1", "activate_days" => "30", "price" => "900", "days" => "90", "unequal" => "1",
      "redeem" => "1", "reward_enabled" => "1", "reason" => "春季门诊安排", "groups" => groups }, actor: admin)
    row = list["items"].sole
    assert_equal [ "安心陪诊组合卡", 90_000, "first", 90, 30, true ], row.values_at("name", "price_cents", "activation", "days", "activate_days", "gift")
    by_name = row["groups"].index_by { |g| g["title"] }
    assert_equal [ 2, 240 ], by_name["门诊"].values_at("units", "duration_minutes")
    selectable = by_name["陪诊任选"]
    assert_equal [ 3, nil ], selectable.values_at("units", "duration_minutes")
    assert_equal [ 240, 120 ], selectable["services"].pluck("duration_minutes")
    assert_equal [ 29_800, 19_800 ], selectable["services"].pluck("price_cents")
    assert_equal row, quote["offer"]
    @regular.update!(price: 31_800, original_price: 36_800)
    assert_equal 31_800, list["items"].sole["groups"].find { |g| g["title"] == "门诊" }.dig("services", 0, "price_cents")
    assert_equal 90_000, quote["due_cents"]
  end

  test "list pages use the last visible id and skip sold out rows even across raw page boundaries" do
    rows = [ @plan ]
    21.times { |i| rows << plan(name: "门诊四季卡#{i}", terms: { "activation" => "purchase", "gift" => false }) }
    22.times { plan(stock: 0) }
    plan(enabled: false)
    MarketingOffer.create!(kind: "coupon", enabled: true, name: "陪诊立减", terms: {})
    first = list
    assert_equal rows.map(&:id).reverse.first(20), first["items"].pluck("id")
    assert_equal first["items"].last["id"], first["next_before_id"]
    assert_equal [ "purchase", nil, false ], first["items"].first.values_at("activation", "activate_days", "gift")
    assert_equal 36_000, quote(row: rows.last)["due_cents"]
    second = list(before: first["next_before_id"])
    assert_equal [ rows.second.id, rows.first.id ], second["items"].pluck("id")
    assert_nil second["next_before_id"]
    assert_nil second["items"].last["activate_days"]
    assert_empty list(before: rows.first.id)["items"]
  end

  test "shared account on a second app retains the buyer limit but another account has its own" do
    @plan.update!(per_user: 1, stock: 2)
    purchase = hold(@buyer, "one")
    assert_empty list["items"]
    quote(status: :conflict)
    assert_empty list(app: @second, headers: auth(@buyer, @second))["items"]
    other_auth = auth(@other, @program)
    assert_equal [ @plan.id ], list(headers: other_auth)["items"].pluck("id")
    hold(@other, "two")
    assert_empty list(headers: other_auth)["items"]
    Marketing::Passes.settle!(purchase: purchase, outcome: "closed", cents: 0)
    assert_equal @plan.id, list["items"].sole["id"]
    assert_equal 36_000, quote["due_cents"]
    assert_empty list(headers: other_auth)["items"]
  end

  test "unresolved collection, retired and paid cards consume capacity but closed and restored ones do not" do
    @plan.update!(stock: 1)
    purchase = hold(@other, "unresolved")
    purchase.update!(payment: { "issue" => "cash" })
    assert_empty list["items"]
    quote(status: :conflict)
    %w[paid retired].each do |state|
      purchase.update!(state: state)
      assert_empty list["items"]
      quote(status: :conflict)
    end
    purchase.update!(state: "refunded")
    assert_equal @plan.id, list["items"].sole["id"]
    assert_equal 36_000, quote["due_cents"]
  end

  test "the original pricing service selects only an expressly chosen coupon and actual free points without any writes" do
    PeizhenPoints.completed!(buyer: @buyer, app: @program, number: "earlier", net_cents: 500_000)
    Points::Ledger.new(@buyer).hold!(key: "held", source: "service", number: "earlier", amount: 2500, deadline: 1.hour.from_now)
    voucher = coupon
    original = Marketing::Passes.price(user: @buyer, offer: @plan, coupon: voucher, use_points: true)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      assert_equal 36_000, list["items"].sole["price_cents"]
      assert_equal [ nil, 0, 0, 0, 36_000 ], totals(quote)
      assert_equal [ nil, 0, 2500, 2500, 33_500 ], totals(quote({ use_points: true }))
      assert_equal [ voucher.id, 2000, 0, 0, 34_000 ], totals(quote({ coupon_id: voucher.id }))
      2.times do
        actual = quote({ coupon_id: voucher.id, use_points: true })
        assert_equal [ voucher.id, 2000, 2500, 2500, 31_500 ], totals(actual)
        assert_equal original.values_at("coupon_id", "discount", "points", "offset", "due"), totals(actual)
      end
    end
    assert_equal "available", voucher.reload.state
    assert_equal 2500, Points::Book.read(@buyer).available
    assert_empty @plan.allocations
    assert_empty MarketingEvent.where(kind: "plan")
    assert_empty PassCard.all
    assert_empty Fund.all
  end

  test "coupon and offer switches, cap and full coverage are all priced by the original service" do
    PeizhenPoints.completed!(buyer: @buyer, app: @program, number: "plan", net_cents: 500_000)
    restricted = coupon("points" => false)
    assert_equal [ restricted.id, 2000, 0, 0, 34_000 ], totals(quote({ coupon_id: restricted.id, use_points: true }))
    ordinary = coupon
    assert_equal [ ordinary.id, 2000, 3400, 3400, 30_600 ], totals(quote({ coupon_id: ordinary.id, use_points: true }))
    covered = coupon("discount" => 39_000)
    assert_equal [ covered.id, 36_000, 0, 0, 0 ], totals(quote({ coupon_id: covered.id, use_points: true }))
    @plan.update!(terms: @plan.terms.merge("redeem" => false))
    assert_equal [ nil, 0, 0, 0, 36_000 ], totals(quote({ use_points: true }))
    assert_empty PassPurchase.all
  end

  test "invalid coupons never fall back to a full price purchase or cross accounts" do
    valid = coupon
    account_b = auth(@buyer, @second)
    assert_equal valid.id, quote({ coupon_id: valid.id }, headers: account_b, app: @second)["coupon_id"]
    quote({ coupon_id: valid.id }, headers: auth(@other, @program), status: :conflict)
    [ { "scope" => "all" }, { "plans" => [ @plan.id + 1 ] }, { "minimum" => 41_000 },
      { "discount" => -10 }, { "points" => 1 }, { "plans" => @plan.id.to_s } ].each do |rules|
      quote({ coupon_id: coupon(rules).id }, status: :conflict)
    end
    valid.update!(state: "held")
    quote({ coupon_id: valid.id }, status: :conflict)
    expired = coupon
    travel 2.days do
      quote({ coupon_id: expired.id }, status: :conflict)
    end
    assert_empty PassPurchase.all
  end

  test "only offered plans and current public services in an open area are visible" do
    other = plan
    old = @plan.lock_version
    @plan.update!(terms: @plan.terms.merge("price" => 46_000))
    quote({ version: old }, status: :conflict)
    assert_equal 46_000, quote["due_cents"]
    @plan.update!(enabled: false)
    assert_equal [ other.id ], list["items"].pluck("id")
    quote(status: :conflict)
    @plan.update!(enabled: true)
    section = Category.create!(name: "专享套餐", kind: "plan")
    @plan.update!(category: section)
    section.update_column(:state, "disabled")
    assert_equal [ other.id ], list["items"].pluck("id")
    quote(status: :conflict)
    @area.update!(enabled: false)
    list(status: :unprocessable_content)
    quote(status: :unprocessable_content)
    assert_empty PassPurchase.all
  end

  test "a single invalid service removes the whole package including changed, paused and closed services" do
    @special.update!(duration: 130)
    assert_hidden
    @special.update!(duration: 120, rules: @special.rules.merge("sale_closed" => true))
    assert_hidden
    @special.update!(rules: @special.rules.except("sale_closed"), enabled: false)
    assert_hidden
    @special.update!(enabled: true)
    @category.update_column(:state, "disabled")
    assert_hidden
    @category.update_column(:state, "active")
    @special.update_column(:rules, @special.rules.except("requires_presence"))
    assert_hidden
  end

  test "corrupt optional terms or incomplete historic groups never expose private or invented data" do
    group = @plan.terms["groups"].values.sole
    [ { "price" => 0 }, { "activation" => "now" }, { "activation" => "purchase", "gift" => true },
      { "days" => 0 }, { "points" => 200, "offset" => 200 }, { "gift" => "true" }, { "unequal" => true }, { "groups" => {} },
      { "groups" => { "other" => group.merge("minutes" => 240) } },
      { "groups" => { "other" => group.except("durations") } },
      { "groups" => { "other" => group.merge("items" => group["items"] + [ @regular.code ]) } },
      { "groups" => { "other" => group, "new" => group } } ].each do |change|
      plan(terms: change)
    end
    assert_equal [ @plan.id ], list["items"].pluck("id")
    quote(row: MarketingOffer.last, status: :conflict)
    assert_equal 36_000, quote["due_cents"]
  end

  test "pricing remains isolated from incidental writes and a contradictory quote is withheld" do
    flow = Marketing::Passes
    original = flow.method(:price)
    inconsistent = false
    flow.define_singleton_method(:price) do |**options|
      result = original.call(**options)
      MarketingOffer.create!(kind: "plan", name: "错误写入", enabled: false, terms: {})
      inconsistent ? result.merge("due" => 1) : result
    end
    assert_no_difference("MarketingOffer.count") { assert_equal 36_000, quote["due_cents"] }
    inconsistent = true
    assert_no_difference("MarketingOffer.count") { quote(status: :conflict) }
    assert_empty @plan.allocations
  ensure
    flow.define_singleton_method(:price, original) if original
  end

  test "strict buyer input excludes duplicate keys, query strings, staff and settlement values" do
    [ "", "?area_id=0", "?area_id=01", "?area_id[]=1", "?area_id=1&area_id=2", "?area_id=1&before_id=0",
      "?area_id=1&before_id=9007199254740992", "?area_id=1&user_id=1" ].each do |search|
      get path + search, headers: @auth
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
    end
    [ { use_points: nil }, { area_id: @area.id.to_s }, { version: "0" }, { version: 0.0 }, { coupon_id: nil },
      { use_points: 1 }, { coupon_id: 0 }, { user_id: @other.id }, { customer: 1 }, { due: 1 }, { points: 0 },
      { confirmed: true }, { coupon_id: 9_007_199_254_740_992 } ].each { |values| quote(values, status: :bad_request) }
    fields = request_fields(@plan)
    post endpoint, headers: @auth, params: fields
    assert_response :bad_request
    post endpoint + "?pay=1", headers: @auth, params: fields, as: :json
    assert_response :bad_request
    post endpoint, headers: @auth.merge("Content-Type" => "application/json"), params: fields.to_json.sub("{", '{"version":0,')
    assert_response :bad_request
    post endpoint, headers: @auth, params: fields.except(:use_points), as: :json
    assert_response :bad_request
    assert_empty PassPurchase.all
  end

  test "session, program feature, disabled identities and demo guard cover the read and trial" do
    original = Marketing.plans
    previous = ENV["STARTER_DEMO_MODE"]
    list(headers: {}, status: :unauthorized)
    quote(headers: {}, status: :unauthorized)
    list(app: @second, status: :unauthorized)
    quote(app: @second, status: :unauthorized)
    Marketing.plans = nil
    list(status: :not_found)
    quote(status: :not_found)
    Marketing.plans = original
    ENV["STARTER_DEMO_MODE"] = "true"
    list
    quote(status: :unprocessable_content)
    assert_equal "demo_submission_blocked", response.parsed_body["code"]
    ENV["STARTER_DEMO_MODE"] = previous
    MiniProgramSession.new(@program, @auth["Authorization"].delete_prefix("Bearer ")).revoke!
    list(status: :unauthorized)
    quote(status: :unauthorized)
    @auth = auth(@buyer, @program)
    @buyer.update!(status: "disabled")
    list(status: :forbidden)
    quote(status: :forbidden)
    assert_empty PassPurchase.all
  ensure
    Marketing.plans = original
    ENV["STARTER_DEMO_MODE"] = previous
  end

  private

  def service(name, price, minutes)
    Service.create!(name: name, price: price, category: @category, enabled: true, duration: minutes,
      rules: { "no_skill_required" => true, "requires_presence" => true })
  end

  def plan(name: "门诊陪诊双次卡", terms: {}, **attributes)
    group = { "title" => "门诊任选", "items" => [ @regular.code, @special.code ], "units" => 2,
      "durations" => { @regular.code => @regular.duration, @special.code => @special.duration } }
    MarketingOffer.create!(name: name, kind: "plan", enabled: true, **attributes,
      terms: { "groups" => { "private-key" => group }, "price" => 36_000, "activation" => "first", "gift" => true,
        "days" => 90, "redeem" => true, "inactive" => { "staff_note" => "不得展示" } }.merge(terms))
  end

  def hold(user, number)
    options = { offer: @plan, user: user }
    Marketing::Passes.reserve!(**options, version: @plan.lock_version, app: @program, number: number,
      expected: Marketing::Passes.price(**options), deadline: 30.minutes.from_now)
  end

  def coupon(snapshot = {})
    terms = { "name" => "套餐专享券", "scope" => "plans", "plans" => [ @plan.id ], "minimum" => 30_000, "discount" => 2000, "points" => true }
    Coupon.create!(user: @buyer, state: "available", source: "claim", starts_at: 1.day.ago, expires_at: 1.day.from_now,
      app: @program, marketing_offer: MarketingOffer.create!(name: "复诊礼遇", kind: "coupon", enabled: true, terms: {}),
      snapshot: terms.merge(snapshot))
  end

  def auth(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(app = @program) = "/api/apps/wechat/#{app.appid}/pass_offers"
  def endpoint(app = @program, row = @plan) = "#{path(app)}/#{row.id}/quote"
  def request_fields(row) = { area_id: @area.id, version: row.lock_version, use_points: false }
  def totals(row) = row.values_at("coupon_id", "discount_cents", "points", "offset_cents", "due_cents")

  def list(before: nil, app: @program, headers: @auth, status: :ok)
    get path(app), headers: headers, params: { area_id: @area.id, before_id: before }.compact
    assert_response status
    return unless status == :ok

    result = response.parsed_body
    assert_equal %w[area_id items next_before_id], result.keys.sort
    assert_equal @area.id, result["area_id"]
    assert_includes response.headers["Cache-Control"], "no-store"
    result["items"].each { |item| assert_offer(item) }
    result
  end

  def quote(values = {}, row: @plan, app: @program, headers: @auth, status: :ok)
    post endpoint(app, row), headers: headers, params: request_fields(row).merge(values), as: :json
    assert_response status
    return unless status == :ok

    result = response.parsed_body
    assert_equal %w[area_id coupon_id discount_cents due_cents offer offset_cents points], result.keys.sort
    assert_equal @area.id, result["area_id"]
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal [ row.id, row.lock_version ], result["offer"].values_at("id", "version")
    assert_offer(result["offer"])
    result
  end

  def assert_offer(row)
    assert_equal %w[activate_days activation days gift groups id name price_cents version], row.keys.sort
    row.fetch("groups").each do |group|
      assert_equal %w[duration_minutes services title units], group.keys.sort
      group.fetch("services").each do |service|
        assert_equal %w[duration_minutes id name price_cents], service.keys.sort
      end
    end
  end

  def assert_hidden
    assert_empty list["items"]
    quote(status: :conflict)
    assert_equal "pass_offer_unavailable", response.parsed_body["code"]
  end
end
