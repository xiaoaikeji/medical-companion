require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramBenefitScopesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @buyer, @other = %w[嘉禾 向南].map { |name| User.create!(platform: "wechat", nickname: name) }
    @program, @second = %w[city care].map do |code|
      app = App.create!(provider: "wechat", appid: code, status: "active")
      [ @buyer, @other ].each { |user| UserApp.create!(app: app, user: user, openid: SecureRandom.hex) }
      app
    end
    @token = issue(@buyer)
    @area = Area.create!(src: "local", src_id: 9130, fullname: "杭州市", name: "杭州", enabled: true)
    @category = Category.create!(name: "门诊陪诊", kind: "service")
    @regular = service("门诊全程陪诊", 29_800, 240)
    @special = service("复诊陪同", 19_800, 120)
  end

  test "no benefit is invented for the basic level and looking does not auto promote" do
    publish
    MembershipRecord.create!(user: @buyer, kind: "service", state: "completed", number: "visit", cents: 8000)
    result = read_scope(membership)
    assert_equal [ "普通会员", nil, nil ], result["level"].values_at("name", "minimum", "discount")
    assert_empty result["items"]
    assert_nil result["next_before_id"]
    assert_equal "basic", Memberships::Account.read(@buyer).current.fetch("level")
  end

  test "single service rules match the original calculation including exclusion and a custom exception outside the default range" do
    excluded = service("检查陪同", 21_800, 180)
    additional = service("日间陪护", 23_800, 180)
    publish("services" => [ @regular.code, excluded.code ], "overrides" => {
      excluded.code => "off", @special.code => { "minimum" => 8000, "discount" => 800 } })
    promote
    result = read_scope(membership)
    assert_equal %w[area_id items level next_before_id], result.keys.sort
    assert_equal @area.id, result["area_id"]
    assert_equal({ "name" => "安心银卡", "minimum" => 20_000, "discount" => 1000 }, result["level"])
    assert_equal [ @special.id, @regular.id ], result["items"].pluck("id")
    assert_equal [ [ 8000, 800 ], [ 20_000, 1000 ] ], result["items"].pluck("minimum", "discount")
    result["items"].each do |item|
      assert_equal %w[discount id minimum name], item.keys.sort
      code = Service.find(item["id"]).code
      assert_equal 0, benefit(code, item["minimum"] - 1)
      assert_equal item["discount"], benefit(code, item["minimum"])
    end
    assert_equal 0, benefit(excluded.code, 30_000)
    assert_equal 0, benefit(additional.code, 30_000)
    assert_empty read_scope(membership, token: issue(@other))["items"]
    assert_equal result, read_scope(membership, app: @second, token: issue(@buyer, @second))
  end

  test "a level with no default can only list its explicit reductions" do
    publish("minimum" => nil, "discount" => nil, "overrides" => { @regular.code => { "minimum" => 800, "discount" => 600 } })
    promote
    row = read_scope(membership)
    assert_equal [ nil, nil ], row["level"].values_at("minimum", "discount")
    assert_equal [ [ @regular.id, 800, 600 ] ], row["items"].pluck("id", "minimum", "discount")
  end

  test "scope pagination includes only the public services in descending order" do
    publish
    promote
    active = [ @regular, @special ] + Array.new(19) { |i| service("陪诊及取药#{i + 1}", 19_800, 120) }
    service("停售陪诊", 12_800, 60).update!(enabled: false)
    service("暂停陪诊", 16_800, 60).update!(rules: @regular.rules.merge("sale_closed" => true))
    first = read_scope(membership)
    assert_equal 20, first["items"].size
    assert_equal first["items"].last["id"], first["next_before_id"]
    last = read_scope("#{membership}&before_id=#{first["next_before_id"]}")
    assert_nil last["next_before_id"]
    assert_equal active.map(&:id).reverse, (first["items"] + last["items"]).pluck("id")
    @area.update!(enabled: false)
    read_scope(membership, status: :unprocessable_content)
  end

  test "an issued coupon keeps its complete frozen service selection when the catalog or offer changes" do
    rows = [
      reward("scope" => "all"),
      reward("scope" => "category", "kind" => "service", "category_id" => @category.id),
      reward("scope" => "items", "items" => [ @special.code, @regular.code ])
    ]
    @regular.update!(name: "门诊预约", enabled: false)
    extra = service("护理服务", 21_900, 180)
    rows.each do |coupon|
      coupon.marketing_offer.update!(enabled: false, name: "已停用的活动", terms: { scope: "items", items: [ extra.code ] })
      row = read_scope("coupons/#{coupon.id}")
      assert_equal %w[discount expires_at id minimum name plan_ids points scope scope_names starts_at status], row.keys.sort
      assert_equal coupon.id, row["id"]
      assert_equal coupon.snapshot["scope"], row["scope"]
      assert_equal coupon.snapshot["names"].values_at(*coupon.snapshot["items"]), row["scope_names"]
      assert_equal [ "复诊陪同", "门诊全程陪诊" ].sort, row["scope_names"].sort
      assert_empty row["plan_ids"]
      assert_equal [ "陪诊关怀券", 20_000, 1200, true, "available" ], row.values_at("name", "minimum", "discount", "points", "status")
      assert_equal [ coupon.starts_at, coupon.expires_at ].map { |time| time.utc.iso8601(3) }, row.values_at("starts_at", "expires_at")
      refute_includes row["scope_names"], extra.name
      read_scope("coupons/#{coupon.id}", token: issue(@other), status: :not_found)
    end
  end

  test "plan coupons never borrow the live offer's terms or disclose its unpublished name" do
    first, second = [ "门诊套餐", "日间陪护套餐" ].map { |name| MarketingOffer.create!(kind: "plan", name: name, terms: {}, enabled: true) }
    coupon = reward("scope" => "plans", "plans" => [ second.id, first.id ])
    first.update!(enabled: false, name: "新价格待审")
    second.update!(name: "已调整项目")
    row = read_scope("coupons/#{coupon.id}")
    assert_equal [ second.id, first.id ], row["plan_ids"]
    assert_empty row["scope_names"]
    refute_includes response.body, first.name
    refute_includes response.body, second.name
    assert_equal row, read_scope("coupons/#{coupon.id}", app: @second, token: issue(@buyer, @second))
    travel_to coupon.expires_at + 1.second do
      assert_equal "expired", read_scope("coupons/#{coupon.id}")["status"]
    end
  end

  test "a missing service scope or a damaged plan selection cannot turn into an unlimited coupon" do
    row = reward("scope" => "all")
    [ { "items" => [] }, { "names" => {} }, { "items" => [ @regular.code, @regular.code ] },
      { "scope" => "plans", "plans" => [ 9, 9 ] }, { "scope" => "plans", "plans" => [ 0 ] } ].each do |patch|
      Coupon.where(id: row.id).update_all(snapshot: row.snapshot.merge(patch))
      read_scope("coupons/#{row.id}", status: :conflict)
    end
  end

  test "the current holder sees only the original card groups including held, used and refunded counts" do
    card = issued_card
    @special.update!(name: "复诊服务新版", duration: 180)
    @regular.update!(enabled: false)
    card.pass_purchase.marketing_offer.update!(name: "当前套餐名称", enabled: false)
    entry(card, "use", "held")
    entry(card, "use", "confirmed")
    entry(card, "use", "closed")
    entry(card, "use", "returned")
    entry(card, "refund", "held")
    entry(card, "refund", "failed")
    entry(card, "refund", "closed")
    entry(card, "refund", "confirmed", units: 2)
    row = read_scope("pass_cards/#{card.id}")
    assert_equal %w[activate_by activated_at activation days expires_at groups id name status], row.keys.sort
    assert_equal [ card.id, "安心陪诊次卡", "active", "first", 90 ], row.values_at("id", "name", "status", "activation", "days")
    group = row["groups"].find { |r| r["title"] == "门诊服务" }
    assert_equal %w[duration_minutes held refunded remaining services title units used], group.keys.sort
    assert_equal [ 6, 1, 2, 1, 2, nil ], group.values_at("units", "remaining", "held", "used", "refunded", "duration_minutes")
    assert_equal [ { "name" => "门诊全程陪诊", "duration_minutes" => 240 }, { "name" => "复诊陪同", "duration_minutes" => 120 } ], group["services"]
    other = row["groups"].find { |r| r["title"] == "复诊服务" }
    assert_equal [ 2, 2, 0, 0, 0, 120 ], other.values_at("units", "remaining", "held", "used", "refunded", "duration_minutes")
    assert_equal row, read_scope("pass_cards/#{card.id}", app: @second, token: issue(@buyer, @second))
    read_scope("pass_cards/#{card.id}", token: issue(@other), status: :not_found)
  end

  test "a transfer changes who may inspect the card immediately and does not activate it" do
    card = issued_card(active: false)
    url = "pass_cards/#{card.id}"
    assert_equal "inactive", read_scope(url)["status"]
    key = Marketing::Passes.gift!(card: card, user: @buyer, number: "pass-a", deadline: 2.hours.from_now)
    assert_equal "gifting", read_scope(url)["status"]
    read_scope(url, token: issue(@other), status: :not_found)
    Marketing::Passes.receive!(token: key, user: @other)
    read_scope(url, status: :not_found)
    row = read_scope(url, token: issue(@other))
    assert_equal "inactive", row["status"]
    assert_equal card.activate_by.utc.iso8601(3), row["activate_by"]
    assert_nil row["activated_at"]
    assert_nil row["expires_at"]
    refute_includes response.body, card.pass_purchase.number
  end

  test "an expired card returns the actual book balance and never invents a new validity period" do
    card = issued_card(activation: "purchase")
    travel_to card.expires_at + 1.second do
      row = read_scope("pass_cards/#{card.id}", token: issue(@buyer))
      assert_equal "expired", row["status"]
      assert_equal card.expires_at.utc.iso8601(3), row["expires_at"]
      assert_equal [ 2, 6 ], row["groups"].pluck("remaining").sort
    end
  end

  test "a published package paid with the original plan coupon retains its promised services and duration" do
    admin = create_authorized_admin!(username: "city_manager", role: "operator")
    plan = MarketingOffer.new(kind: "plan")
    group = { "title" => "复诊", "items" => [ @special.code ], "units" => "3", "minutes" => "120" }
    Marketing::Configuration.save!(plan, { "name" => "回访关怀卡", "version" => "0", "enabled" => "1",
      "activation" => "purchase", "price" => "400", "days" => "90", "groups" => { "0" => group },
      "reason" => "社区复诊安排" }, actor: admin)
    coupon = reward("scope" => "plans", "plans" => [ plan.id ], "minimum" => 0, "discount" => 40_000)
    options = { offer: plan, user: @buyer, coupon: coupon }
    order = Marketing::Passes.reserve!(**options, app: @program, number: "clinic-spring", version: plan.lock_version,
      expected: Marketing::Passes.price(**options), deadline: 15.minutes.from_now)
    assert_equal "held", read_scope("coupons/#{coupon.id}")["status"]
    card = Marketing::Passes.settle!(purchase: order, outcome: "paid", cents: 0, paid_at: Time.current)
    assert_equal "used", read_scope("coupons/#{coupon.id}")["status"]
    @special.update!(name: "复诊陪同新版", duration: 160)
    plan.update!(enabled: false)
    result = read_scope("pass_cards/#{card.id}")
    assert_equal [ "active", "purchase", 90, nil ], result.values_at("status", "activation", "days", "activate_by")
    assert_equal [ "复诊", 3, 3, 120 ], result["groups"].sole.values_at("title", "units", "remaining", "duration_minutes")
    assert_equal({ "name" => "复诊陪同", "duration_minutes" => 120 }, result["groups"].sole["services"].sole)
  end

  test "a whole card refund freeze does not erase the book balance or expose its refund request" do
    card = issued_card
    card.pass_purchase.update!(refund: { items: [ { status: "requested", card_action: "void", refund_no: "hidden" } ] })
    result = read_scope("pass_cards/#{card.id}")
    assert_equal "held", result["status"]
    assert_equal [ 2, 6 ], result["groups"].pluck("remaining").sort
    refute_includes response.body, "hidden"
    card.pass_purchase.update!(state: "retired")
    assert_equal "refunded", read_scope("pass_cards/#{card.id}")["status"]
  end

  test "an incomplete card agreement, impossible time or corrupt ledger is unavailable, not rebuilt" do
    card = issued_card
    terms = card.pass_purchase.snapshot
    group = terms["groups"].fetch("bucket_a")
    [ { "title" => nil }, { "names" => {} }, { "durations" => {} }, { "minutes" => 900 },
      { "items" => [] }, { "units" => -1 } ].each do |patch|
      changed = terms.deep_dup
      changed["groups"]["bucket_a"] = group.merge(patch)
      PassPurchase.where(id: card.pass_purchase_id).update_all(snapshot: changed)
      read_scope("pass_cards/#{card.id}", status: :conflict)
    end
    PassPurchase.where(id: card.pass_purchase_id).update_all(snapshot: terms)
    opened = card.activated_at
    card.update!(activated_at: nil)
    read_scope("pass_cards/#{card.id}", status: :conflict)
    card.update!(activated_at: opened)
    old = card.pass_entries.create!(kind: "use", state: "held", bucket: "removed", number: "old", user: @buyer, units: 1)
    read_scope("pass_cards/#{card.id}", status: :conflict)
    old.update!(state: "closed")
    assert_equal "active", read_scope("pass_cards/#{card.id}")["status"]
    entry(card, "refund", "confirmed", units: 7)
    read_scope("pass_cards/#{card.id}", status: :conflict)
  end

  test "the buyer role must be current for all three views and switching cannot revive the old page" do
    coupon = reward("scope" => "all")
    card = issued_card
    urls = [ membership, "coupons/#{coupon.id}", "pass_cards/#{card.id}" ]
    Taker.create!(area: @area, user: @buyer, name: "叶杉", nickname: "小叶", status: 4, phone: "13000001234")
    get path("session/role"), headers: auth(@token)
    original = response.parsed_body.fetch("role_version")
    staff = switch("staff", original)
    urls.each do |url|
      read_scope(url, role: staff, status: :conflict)
      read_scope(url, status: :conflict)
      read_scope(url, token: issue(@buyer), status: :ok)
    end
    current = switch("user", staff)
    urls.each do |url|
      read_scope(url, role: original, status: :conflict)
      read_scope(url, role: current)
    end
  end

  test "only strictly scoped authenticated reads are accepted" do
    coupon = reward("scope" => "all")
    card = issued_card
    [ membership, "coupons/#{coupon.id}", "pass_cards/#{card.id}" ].each do |url|
      read_scope(url, token: nil, status: :unauthorized)
      read_scope(url, app: @second, status: :unauthorized)
      read_scope(url, body: '{"owner":49}', status: :bad_request)
      read_scope(url + (url == membership ? "&user_id=1" : "?user_id=1"), status: :bad_request)
    end
    %w[membership/benefits membership/benefits?area_id=1&area_id=2 membership/benefits?area_id=1&before_id=0
      coupons/01 coupons/0 pass_cards/9007199254740992].each { |url| read_scope(url, status: :bad_request) }
    MiniProgramSession.new(@program, @token).revoke!
    read_scope(membership, status: :unauthorized)
  end

  private

  def issue(user, app = @program) = MiniProgramSession.issue!(UserApp.for_app(app).find_by!(user: user)).fetch(:token)
  def auth(token) = token ? { "Authorization" => "Bearer #{token}" } : {}
  def path(url, app = @program) = "/api/apps/wechat/#{app.appid}/#{url}"
  def membership = "membership/benefits?area_id=#{@area.id}"
  def benefit(code, total) = PeizhenMemberships.benefit(buyer: @buyer, service: code, subtotal: total, kind: "service").fetch("discount")

  def switch(name, version)
    post path("session/role/#{name}"), params: { role_version: version }, as: :json, headers: auth(@token)
    assert_response :ok
    response.parsed_body.fetch("role_version")
  end

  def read_scope(url, status: :ok, token: @token, app: @program, role: nil, body: nil)
    headers = auth(token)
    headers["X-Role-Version"] = role if role
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get path(url, app), headers: headers, env: (body ? { "RAW_POST_DATA" => body } : {})
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/bucket_|holder_id|purchase_id|user_id|gift_key|reference_cents|transaction|app_id|coupon_id|private_note|marketing_offer|openid|SV-/, response.body)
    return unless status == :ok
    response.parsed_body
  end

  def service(name, price, duration)
    Service.create!(name: name, price: price, category: @category, enabled: true, duration: duration,
      rules: { no_skill_required: true, requires_presence: true })
  end

  def publish(params = {})
    admin = create_authorized_admin!(username: "city_manager", role: "super_admin")
    level = { "code" => "silver", "name" => "安心银卡", "enabled" => true, "rank" => 1, "count" => 1,
      "auto" => true, "minimum" => 20_000, "discount" => 1000 }.merge(params)
    Memberships::Rules.publish!(actor: admin, version: Memberships::Rules.current.version,
      basis: "count", mode: "difference", levels: [ level ], reason: "全市陪诊礼遇")
  end

  def promote
    PeizhenMemberships.completed!(buyer: @buyer, app: @program, number: "visit", kind: "service", paid_cents: 25_000, completed: true)
  end

  def reward(params)
    terms = { "discount" => 1200, "minimum" => 20_000, "points" => true, "days" => 7, "private_note" => "internal" }.merge(params)
    offer = MarketingOffer.create!(name: "陪诊关怀券", kind: "coupon", enabled: true, terms: terms)
    Marketing::Coupons.issue!(offer: offer, user: @buyer, app: @program, number: "issue-#{offer.id}", source: "claim")
  end

  def issued_card(active: true, activation: "first")
    offer = MarketingOffer.create!(name: "安心陪诊次卡", kind: "plan", enabled: true, terms: {})
    main = { title: "门诊服务", items: [ @regular.code, @special.code ], units: 6, reference_cents: 18_800,
      names: { @regular.code => @regular.name, @special.code => @special.name },
      durations: { @regular.code => 240, @special.code => 120 } }
    follow_up = { title: "复诊服务", items: [ @special.code ], units: 2, minutes: 120,
      names: { @special.code => @special.name }, durations: { @special.code => 120 } }
    terms = { name: offer.name, groups: { bucket_a: main, bucket_b: follow_up },
      activation: activation, days: 90, gift: activation == "first" }
    purchase = PassPurchase.create!(user: @buyer, app: @program, marketing_offer: offer, number: BusinessNumber.generate,
      state: "paid", paid: 100_000, paid_at: Time.current, snapshot: terms)
    PassCard.create!(pass_purchase: purchase, holder: @buyer, activate_by: (30.days.from_now if activation == "first"),
      activated_at: (Time.current if active), expires_at: (90.days.from_now if active))
  end

  def entry(card, kind, state, units: 1)
    card.pass_entries.create!(kind: kind, state: state, bucket: "bucket_a", number: BusinessNumber.generate,
      item: (@regular.code if kind == "use"), units: units, user: @buyer)
  end
end
