require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramCouponOffersTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  OFFER_FIELDS = %w[claim_from claim_until days discount expires_at id minimum name points scope scope_names starts_at version].freeze
  COUPON_FIELDS = %w[discount expires_at id minimum name points scope starts_at status].freeze
  MAX = 9_007_199_254_740_991

  setup do
    @program, @alternate = %w[claimsA claimsB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @buyer, @other = %w[甲 乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    [ @buyer, @other ].product([ @program, @alternate ]).each do |user, app|
      UserApp.create!(user: user, app: app, openid: SecureRandom.hex)
    end
    @headers = auth
    @category = Category.create!(name: "门诊", kind: "service")
    @child = Category.create!(name: "陪同", kind: "service", parent: @category)
    @service = Service.create!(name: "门诊陪同", price: 20_000, category: @child, enabled: true, duration: 120,
      rules: { no_skill_required: true, requires_presence: true })
  end

  test "all four available scopes are public without stock, private keys, catalog codes or recipient details" do
    all = offer(name: "单次服务券", terms: { "minimum" => 0 })
    item = offer(name: "门诊满减", terms: { "scope" => "items", "items" => [ @service.code ], "points" => false })
    category = offer(name: "分类满减", terms: { "scope" => "category", "kind" => "service", "category_id" => @category.id })
    plan = MarketingOffer.create!(name: "关怀套餐", kind: "plan", enabled: true, terms: {})
    plans = offer(name: "购卡满减", terms: { "scope" => "plans", "plans" => [ plan.id ] })
    @capture = true
    result = list
    assert_nil result["next_before_id"]
    assert_equal [ plans.id, category.id, item.id, all.id ], result["items"].pluck("id")
    assert_equal [ [ "关怀套餐" ], [ "门诊陪同" ], [ "门诊陪同" ], [] ], result["items"].pluck("scope_names")
    assert_equal [ true, true, false, true ], result["items"].pluck("points")
    assert_empty Coupon.all
    assert_empty MarketingEvent.all
    issued = [ plans, category, item, all ].map do |row|
      received = claim(row, key: "first_#{row.id}")
      assert_equal received, claim(row, key: "first_#{row.id}", headers: auth)
      received
    end
    assert_equal 4, Coupon.count
    assert_equal 4, MarketingEvent.where(kind: "coupon", action: "issue").count
    assert_equal [ @service.code ], Coupon.find(issued[1]["id"]).snapshot["items"]
    assert_equal [ plan.id ], Coupon.find(issued.first["id"]).snapshot["plans"]
    assert_equal [ @service.code ], Coupon.find(issued.last["id"]).snapshot["items"]
    refute_includes result.to_json, @service.code
    assert_empty list["items"]
    get path("coupons", @alternate), headers: auth(@alternate)
    assert_response :ok
    assert_equal issued.reverse, response.parsed_body["items"]
    assert_equal 4, list(headers: auth(@program, @other))["items"].size
  end

  test "a fixed future use period is independent of the claim window and relative days start at actual receipt" do
    travel_to Time.current.tomorrow.change(hour: 10) do
      window = { "claim_from" => Time.current.iso8601, "claim_until" => 1.day.from_now.iso8601 }
      fixed = offer(name: "下周券", terms: window.merge("start" => 7.days.from_now.iso8601, "end" => 12.days.from_now.iso8601))
      relative = offer(name: "领取后七天", terms: window)
      @capture = true
      rows = list.fetch("items")
      assert_equal [ relative.id, fixed.id ], rows.pluck("id")
      assert_equal [ 7, nil ], rows.pluck("days")
      assert_equal [ Time.current.utc.iso8601(3), 1.day.from_now.utc.iso8601(3) ], rows.first.values_at("claim_from", "claim_until")
      assert_equal 7.days.from_now.utc.iso8601(3), rows.first["expires_at"]
      travel 1.hour
      one = claim(fixed)
      two = claim(relative)
      assert_equal "future", one["status"]
      assert_equal rows.last.values_at("starts_at", "expires_at"), one.values_at("starts_at", "expires_at")
      assert_equal "available", two["status"]
      assert_equal [ Time.current.utc.iso8601(3), 7.days.from_now.utc.iso8601(3) ], two.values_at("starts_at", "expires_at")
      @capture = false
      travel 23.hours
      assert_empty list(headers: auth(@program, @other))["items"]
      reject_claim(relative, key: "closed", code: "coupon_claim_closed")
      travel 8.days
      assert_equal "expired", claim(relative)["status"]
      assert_equal "available", claim(fixed)["status"]
      assert_equal 2, Coupon.count
    end
  end

  test "the ledger binds the first origin and version while the account shares its personal limit" do
    row = offer(stock: nil, per_user: 2)
    version = row.lock_version
    result = claim(row, key: "once")
    alt = auth(@alternate)
    reject_claim(row, app: @alternate, headers: alt, key: "once", code: "coupon_claim_conflict")
    assert_equal 1, Coupon.count
    other = claim(row, app: @alternate, headers: alt, key: "again")
    assert_not_equal result["id"], other["id"]
    reject_claim(row, key: "third", code: "coupon_claim_limit")
    assert_empty list["items"]
    assert_empty list(app: @alternate, headers: alt)["items"]
    assert_equal [ row.id ], list(headers: auth(@program, @other))["items"].pluck("id")
    row.update!(enabled: false, name: "变更后的活动")
    assert_equal result, claim(row, key: "once", version: version)
    reject_claim(row, key: "once", code: "coupon_claim_conflict")
    reject_claim(offer, key: "once", code: "coupon_claim_conflict")
    assert_equal [ @program.id, @alternate.id ], Coupon.order(:id).pluck(:app_id)
    assert_equal 2, MarketingEvent.where(action: "issue").count
  end

  test "the look-ahead counts only currently claimable offers and supports an empty last page" do
    rows = 22.times.map do |i|
      available = offer(name: "活动#{i}")
      offer(terms: { "channels" => [ "admin" ] })
      offer(enabled: false)
      available
    end.reverse
    first = list
    assert_equal rows.first(20).pluck(:id), first["items"].pluck("id")
    assert_equal rows[19].id, first["next_before_id"]
    second = list(query: { before_id: first["next_before_id"] })
    assert_equal rows.last(2).pluck(:id), second["items"].pluck("id")
    assert_nil second["next_before_id"]
    assert_empty list(query: { before_id: rows.last.id })["items"]
  end

  test "hidden channels, future windows and disabled or closed activities never issue through this endpoint" do
    rows = [ offer(enabled: false), offer(terms: { "channels" => %w[admin newcomer] }),
      offer(terms: { "channels" => [] }), offer(terms: { "channels" => "claim" }),
      offer(terms: { "claim_from" => 1.day.from_now.iso8601 }) ]
    plan = MarketingOffer.create!(kind: "plan", name: "内部方案", enabled: true, terms: {})
    rows.each { |row| reject_claim(row, status: :not_found) }
    reject_claim(plan, status: :not_found)
    expired = offer(terms: { "start" => 5.days.ago.iso8601, "end" => 1.day.ago.iso8601 })
    closed = offer(terms: { "claim_until" => 1.day.ago.iso8601 })
    [ expired, closed ].each { |row| reject_claim(row, code: "coupon_claim_closed") }
    assert_empty list["items"]
    legacy = offer
    legacy.update!(terms: legacy.terms.except("channels"))
    assert_equal [ legacy.id ], list["items"].pluck("id")
    claim(legacy)
    assert_equal "claim", Coupon.sole.source
    assert_nil MarketingEvent.sole.actor_id
  end

  test "malformed economics, periods, empty categories and unavailable services or plans are not claimable" do
    empty = Category.create!(kind: "service", name: "无项目")
    plan = MarketingOffer.create!(kind: "plan", name: "旧套餐", enabled: false, terms: {})
    [ { "minimum" => -1 }, { "discount" => 0 }, { "discount" => MAX + 1 }, { "points" => "1" },
      { "days" => 0 }, { "days" => "1" }, { "claim_from" => "malformed" },
      { "start" => 1.day.from_now.iso8601 }, { "end" => 10.days.from_now.iso8601 },
      { "scope" => "items", "items" => [] }, { "scope" => "items", "items" => [ "hidden_sample" ] },
      { "scope" => "category", "kind" => "service", "category_id" => empty.id },
      { "scope" => "plans", "plans" => [ plan.id ] }, { "scope" => "plans", "plans" => [] },
      { "scope" => "unknown" } ].each do |terms|
      reject_claim(offer(terms: terms), code: "coupon_unavailable")
    end
    assert_empty list["items"]
    active = [ offer, offer(terms: { "scope" => "items", "items" => [ @service.code ] }),
      offer(terms: { "scope" => "category", "kind" => "service", "category_id" => @category.id }) ]
    assert_equal active.reverse.pluck(:id), list["items"].pluck("id")
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    active.each { |row| reject_claim(row, code: "coupon_unavailable") }
    assert_empty list["items"]
    assert_empty Coupon.all
  end

  test "version changes require a fresh decision and holding or using the original never releases personal capacity" do
    row = offer
    old = list["items"].sole
    row.update!(terms: row.terms.merge("minimum" => 21_000))
    reject_claim(row, body: { key: "trial", version: old["version"] }, code: "coupon_offer_changed")
    issued = claim(row, key: "trial")
    assert_equal 21_000, issued["minimum"]
    coupon = Coupon.find(issued["id"])
    coupon.update!(state: "held", order_number: "held")
    assert_equal "held", claim(row, key: "trial")["status"]
    coupon.update!(state: "used")
    assert_equal "used", claim(row, key: "trial")["status"]
    reject_claim(row, code: "coupon_claim_limit")
    assert_empty list["items"]
    assert_equal 1, row.allocations.count
  end

  test "expired administrator and newcomer issues count in both limits but replacement vouchers do not" do
    row = offer(stock: 3, per_user: 2)
    issued = %w[admin newcomer].map do |source|
      row.coupons.create!(user: @buyer, app: @alternate, source: source, state: "expired", starts_at: 2.days.ago,
        expires_at: 1.day.ago, snapshot: row.snapshot)
    end
    row.coupons.create!(user: @buyer, app: @alternate, source: "replace", state: "available", starts_at: 1.day.ago,
      expires_at: 1.day.from_now, replacement_for: issued.first, snapshot: row.snapshot)
    assert_equal 2, row.allocations.count
    assert_empty list["items"]
    reject_claim(row, code: "coupon_claim_limit")
    other = auth(@alternate, @other)
    assert_equal [ row.id ], list(app: @alternate, headers: other)["items"].pluck("id")
    claim(row, user: @other, app: @alternate, headers: other)
    assert_equal 3, row.allocations.count
    assert_empty list(app: @alternate, headers: other)["items"]
    reject_claim(row, key: "last", app: @alternate, headers: other, code: "coupon_sold_out")
    assert_equal 4, row.coupons.count
  end

  test "keys are account scoped and unlimited offers still require one explicit request per issuance" do
    row = offer(stock: nil, per_user: nil)
    one = claim(row, key: "same")
    two = claim(row, key: "same", user: @other, headers: auth(@program, @other))
    assert_not_equal one["id"], two["id"]
    assert_equal one, claim(row, key: "same")
    assert_equal two, claim(row, key: "same", user: @other, headers: auth(@program, @other))
    assert_equal 2, MarketingEvent.distinct.count(:number)
    assert_equal 2, Coupon.count
    assert_equal [ row.id ], list["items"].pluck("id")
    assert_not_equal one["id"], claim(row, key: "only_new_intent")["id"]
    assert_equal 3, row.allocations.count
  end

  test "only strict JSON can submit a safe version and an intent and no other identities or terms" do
    row = offer
    valid = { key: "first", version: row.lock_version }
    [ {}, [], [ valid ], valid.except(:key), valid.except(:version),
      *[ -1, MAX + 1, "0", 0.0, true, nil, [], {} ].map { |v| valid.merge(version: v) },
      *[ nil, false, 0, "a b", "", "a" * 65, "a.", [], {} ].map { |v| valid.merge(key: v) },
      *%i[user_id appid offer_id source actor_id number reason minimum discount expires_at].map { |k| valid.merge(k => "hidden_sample") }
    ].each do |body|
      reject_claim(row, body: body, status: :bad_request, code: "invalid_coupon_claim")
    end
    post path(route(row)), params: valid, headers: @headers
    assert_response :bad_request
    post "#{path(route(row))}?source=admin", params: valid, as: :json, headers: @headers
    assert_response :bad_request
    post path(route(row)), params: valid.to_json.sub("{", '{"key":"old",'), headers: @headers.merge("CONTENT_TYPE" => "application/json")
    assert_response :bad_request
    [ "01", "0", "bad", "#{MAX + 1}" ].each do |id|
      request_coupon("coupon_offers/#{id}/claim", valid, status: :not_found)
    end
    [ { page: 1 }, { before_id: [ "1" ] }, { before_id: "01" }, { before_id: "0" }, { before_id: MAX + 1 } ].each do |input|
      assert_equal "invalid_query", request_coupon("coupon_offers", input, status: :bad_request)["code"]
    end
    get path("coupon_offers"), params: valid, headers: @headers, as: :json
    assert_response :bad_request
    assert_empty Coupon.all
    assert_empty MarketingEvent.all
  end

  test "revocation, app changes, disabled coupons and demo write restrictions never allow a claim" do
    old = ENV["STARTER_DEMO_MODE"]
    prior = Marketing.coupons
    row = offer
    denied = lambda do |status, options|
      request_coupon("coupon_offers", {}, status: status, **options)
      reject_claim(row, status: status, **options)
    end
    denied.call(:unauthorized, { headers: {} })
    denied.call(:unauthorized, { app: @alternate })
    ENV["STARTER_DEMO_MODE"] = "1"
    assert_equal [ row.id ], list["items"].pluck("id")
    reject_claim(row, status: :unprocessable_content, code: "demo_submission_blocked")
    ENV["STARTER_DEMO_MODE"] = old
    Marketing.coupons = nil
    denied.call(:not_found, {})
    Marketing.coupons = prior
    identity = UserApp.for_app(@program).find_by!(user: @buyer)
    identity.update!(status: "disabled")
    denied.call(:forbidden, {})
    identity.update!(status: "active")
    denied.call(:unauthorized, {})
    @headers = auth
    @buyer.update!(status: "disabled")
    denied.call(:forbidden, {})
    @program.update!(status: "disabled")
    denied.call(:forbidden, {})
    assert_empty Coupon.all
  ensure
    ENV["STARTER_DEMO_MODE"] = old
    Marketing.coupons = prior
  end

  test "failed event writes and mismatched service results restore the last slot" do
    row = offer(stock: 1)
    callback = ->(event) { raise Marketing::Error, "hidden_sample" if event.action == "issue" }
    begin
      MarketingEvent.set_callback(:create, :before, callback)
      reject_claim(row, code: "coupon_unavailable")
    ensure
      MarketingEvent.skip_callback(:create, :before, callback)
    end
    original = Marketing::Coupons.method(:issue!)
    begin
      Marketing::Coupons.define_singleton_method(:issue!) do |**args|
        original.call(**args)
        nil
      end
      reject_claim(row, code: "coupon_unavailable")
    ensure
      Marketing::Coupons.define_singleton_method(:issue!, original)
    end
    drift = ->(saved) { saved.snapshot["discount"] += 1 }
    begin
      Coupon.set_callback(:create, :before, drift)
      reject_claim(row, code: "coupon_unavailable")
    ensure
      Coupon.skip_callback(:create, :before, drift)
    end
    assert_empty row.allocations
    claim(row)
    assert_equal 1, row.allocations.count
  end

  private

  def offer(name: "陪诊关怀券", terms: {}, stock: 10, per_user: 1, enabled: true)
    base = { "discount" => 3000, "minimum" => 20_000, "scope" => "all", "points" => true,
      "channels" => %w[claim admin], "inactive" => { "days" => 99 }, "private_note" => "hidden_sample" }
    base["days"] = 7 unless terms.key?("start")
    MarketingOffer.create!(name: name, kind: "coupon", enabled: enabled, stock: stock, per_user: per_user, terms: base.merge(terms))
  end

  def auth(app = @program, user = @buyer)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity)[:token]}" }
  end

  def path(action, app = @program) = "/api/apps/wechat/#{app.appid}/#{action}"
  def route(row) = "coupon_offers/#{row.id}/claim"

  def request_coupon(action, body, status: :ok, app: @program, headers: @headers)
    if action == "coupon_offers"
      get path(action, app), headers: headers, params: body
    else
      post path(action, app), headers: headers, params: body, as: :json
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    return assert_empty(response.body) if status == :not_found

    refute_match(/hidden_sample|inactive|channels|newcomer|admin|stock|per_user|user_id|actor_id|identity|coupon_id|offer_id|snapshot|openid|private_note|SV-/, response.body)
    response.parsed_body
  end

  def list(query: {}, **options)
    result = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      request_coupon("coupon_offers", query, **options)
    end
    assert_equal %w[items next_before_id], result.keys.sort
    result["items"].each { |item| assert_equal OFFER_FIELDS, item.keys.sort }
    result
  end

  def claim(row, key: "intent_#{row.id}", version: row.lock_version, app: @program, user: @buyer, **options)
    result = request_coupon(route(row), { key: key, version: version }, app: app, **options)
    assert_equal COUPON_FIELDS, result.keys.sort
    coupon = Coupon.find(result.fetch("id"))
    assert_equal [ user.id, app.id, row.id, "claim", nil, version ],
      [ coupon.user_id, coupon.app_id, coupon.marketing_offer_id, coupon.source, coupon.replacement_for_id, coupon.snapshot["version"] ]
    event = MarketingEvent.find_by!(coupon: coupon, action: "issue")
    assert_equal [ user.id, app.id, nil, { "offer" => row.id, "version" => version, "source" => "claim" } ],
      event.values_at(:user_id, :app_id, :actor_id, :facts)
    assert_match(/\Aclaim\.[a-f0-9]{64}\z/, event.number)
    assert_equal "[FILTERED]", request.filtered_parameters["key"]
    assert_equal [ coupon.status, coupon.starts_at.utc.iso8601(3), coupon.expires_at.utc.iso8601(3) ],
      result.values_at("status", "starts_at", "expires_at")
    result
  end

  def reject_claim(row, key: "refused", body: nil, status: :conflict, code: nil, **options)
    result = assert_no_difference([ "Coupon.count", "MarketingEvent.count" ]) do
      request_coupon(route(row), body || { key: key, version: row.lock_version }, status: status, **options)
    end
    if code
      assert_equal %w[code message], result.keys.sort
      assert_equal code, result["code"]
    end
    result
  end
end
