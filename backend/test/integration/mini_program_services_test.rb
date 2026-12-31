require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramServicesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @a, @b = %w[serviceA serviceB].map { |id| App.create!(provider: "wechat", appid: id, status: "active") }
    @area, @other = %w[杭州市 南昌市].map.with_index do |name, n|
      Area.create!(src: "fixture", src_id: n + 1, name: name, fullname: name, enabled: true)
    end
    @booking = Setting.create!(key: "booking", settings: { max_days: 7, hidden: "private" })
    @root = Category.create!(name: "就医陪诊", kind: "service", position: "首页", note: "private")
    @branch = Category.create!(name: "门诊", kind: "service", parent: @root)
    @leaf = Category.create!(name: "复诊", kind: "service", parent: @branch)
    @home = Category.create!(name: "上门", kind: "service", sort_order: -1)
    @row = service("半日陪诊", @leaf, sort: 3, original_price: 32800,
      details: { intro: "协助办理手续", tags: "门诊陪同", steps: "会合", notice: "请带就诊材料",
        included: "陪同就诊", excluded: "检查费", homepage: { position: "首页" }, attachment: "private" },
      rules: { advance_booking: 120, commission: "private", required_documents: [ 1 ],
        overtime: { unit_minutes: 60, unit_cents: 5000, note: "private" } })
  end

  test "B sends only its own explicit, currently available slots on the first unfiltered page" do
    target = service("后页项目", @home, sort: 100)
    20.times { |n| service("项目#{n}", @root) }
    banner = { "enabled" => true, "service_id" => target.id, "line_one" => "从取号到就诊取药，",
      "line_two" => "小艾陪您一路走！", "button" => "private" }
    shortcuts = { "half_day_service_id" => @row.id, "care" => @home.id, "agency" => @root.id }
    config = { appearance: "B", second_banner: banner, second_shortcuts: shortcuts.merge("family" => @root.id),
      service_banner: banner, service_shortcuts: { care: @root.id } }
    @a.update!(page_presentation: config)
    first = read
    assert_equal banner.except("enabled", "button"), first.fetch("second_banner")
    assert_not_includes first["items"].pluck("id"), target.id
    assert_equal shortcuts, first.fetch("second_shortcuts")
    assert_empty first.slice("service_banner", "service_shortcuts")
    [ read(page: 2), read(category_id: @root.id), read(target.id), read(app: @b) ].each do |result|
      assert_empty result.slice("second_banner", "second_shortcuts")
    end
    reject_query(400, "invalid_query", entry: "clock")
    reject_query(400, "invalid_query", second_shortcuts: "care")
    %w[A C].each do |theme|
      @a.update!(page_presentation: config.merge(appearance: theme, service_banner: nil))
      assert_empty read.slice("second_banner", "second_shortcuts")
    end
    @a.update!(page_presentation: config.merge(second_banner: banner.merge("line_two" => " "),
      second_shortcuts: { care: @branch.id, half_day_service_id: "1", agency: @root.id }))
    assert_equal({ "agency" => @root.id }, read.fetch("second_shortcuts"))
    refute read.key?("second_banner")
    @a.update!(page_presentation: config.except(:second_shortcuts))
    assert read.key?("second_banner")
    refute read.key?("second_shortcuts")
    @a.update!(page_presentation: config)
    @row.update!(rules: @row.rules.merge("sale_closed" => true))
    assert_equal shortcuts.except("half_day_service_id"), read.fetch("second_shortcuts")
    assert read.key?("second_banner")
    @home.update_column(:state, "disabled")
    assert_equal({ "agency" => @root.id }, read.fetch("second_shortcuts"))
    refute read.key?("second_banner")
    @other.update!(enabled: false)
    reject_query(422, "area_unavailable", area_id: @other.id)
    @a.update!(status: "disabled")
    get path(nil), params: { area_id: @area.id }
    assert_response :forbidden
    assert_empty response.parsed_body.slice("second_banner", "second_shortcuts")
  end

  test "only explicitly bound, active first-level service categories appear in the initial A directory" do
    refute read.key?("service_shortcuts")
    plan = Category.create!(kind: "plan", name: "方案")
    stored = { "family" => @home.id, "agency" => @leaf.id, "care" => @root.id, "advisor" => @root.id }
    @a.update!(page_presentation: { service_shortcuts: stored })
    assert_equal({ "care" => @root.id, "family" => @home.id }, read.fetch("service_shortcuts"))
    refute read(app: @b).key?("service_shortcuts")
    refute read(page: 2).key?("service_shortcuts")
    refute read(category_id: @root.id).key?("service_shortcuts")
    refute read(@row.id).key?("service_shortcuts")
    assert_equal [ @row.id ], read(category_id: @root.id).fetch("items").pluck("id")
    reject_query(400, "invalid_query", service_shortcuts: "1")
    @a.update!(page_presentation: { service_shortcuts: stored.merge("agency" => plan.id) })
    refute read["service_shortcuts"].key?("agency")
    %w[B C].each do |appearance|
      @a.update!(page_presentation: { appearance: appearance, service_shortcuts: stored })
      refute read.key?("service_shortcuts")
    end
    @a.update!(page_presentation: { appearance: "A", service_shortcuts: stored })
    @other.update!(enabled: false)
    reject_query(422, "area_unavailable", area_id: @other.id)
    @root.update_column(:state, "disabled")
    assert_equal({ "family" => @home.id }, read.fetch("service_shortcuts"))
    reject_query(422, "category_unavailable", category_id: @root.id)
    @home.update_column(:state, "archived")
    refute read.key?("service_shortcuts")
    @a.update!(status: "disabled")
    get path(nil), params: { area_id: @area.id }
    assert_response :forbidden
    refute response.parsed_body.key?("service_shortcuts")
  end

  test "only the current app and first open-area directory may promote an independently sellable project" do
    refute read.key?("service_banner")
    target = service("后页项目", @home, sort: 100)
    20.times { |n| service("项目#{n}", @root) }
    banner = { "enabled" => true, "service_id" => target.id, "line_one" => "标题一", "line_two" => "标题二",
      "button" => "查看", "note" => "private" }
    @a.update!(page_presentation: { service_banner: banner })
    first = read
    assert_equal banner.except("enabled", "note"), first.fetch("service_banner")
    assert_not_includes first["items"].pluck("id"), target.id
    second = read(page: 2)
    assert_includes second["items"].pluck("id"), target.id
    refute second.key?("service_banner")
    refute read(category_id: @root.id).key?("service_banner")
    refute read(target.id).key?("service_banner")
    refute read(app: @b).key?("service_banner")
    reject_query(400, "invalid_query", service_id: target.id)
    [ { "enabled" => false }, { "line_one" => "" }, { "service_id" => -1 }, { "button" => 1 } ].each do |change|
      @a.update!(page_presentation: { service_banner: banner.merge(change) })
      refute read.key?("service_banner")
    end
    %w[B C].each do |theme|
      @a.update!(page_presentation: { appearance: theme, service_banner: banner })
      refute read.key?("service_banner")
    end
    @a.update!(page_presentation: { appearance: "A", service_banner: banner })
    @other.update!(enabled: false)
    reject_query(422, "area_unavailable", area_id: @other.id)
    assert_equal target.id, read.dig("service_banner", "service_id")
    @home.update_column(:state, "disabled")
    refute read.key?("service_banner")
    @home.update_column(:state, "active")
    target.update!(rules: target.rules.merge("sale_closed" => true))
    refute read.key?("service_banner")
    reject_query(404, "service_unavailable", target.id)
    @a.update!(status: "disabled")
    get path(nil), params: { area_id: @area.id }
    assert_response :forbidden
    refute response.parsed_body.key?("service_banner")
  end

  test "one common home configuration serves every appearance with only currently available targets" do
    target = service("后页项目", @home, sort: 100)
    promo = { "enabled" => true, "service_id" => target.id, "line_one" => "字" * 11, "line_two" => "标题二",
      "button" => "查看", "note" => "private" }
    shortcuts = { "half_day_service_id" => @row.id, "agency" => @root.id, "care" => @home.id, "family" => @root.id }
    config = { home_promo: promo, home_shortcuts: shortcuts.merge("advisor" => @root.id),
      service_shortcuts: { care: @root.id } }
    %w[A B C].each do |appearance|
      @a.update!(page_presentation: config.merge(appearance: appearance))
      data = read
      assert_equal promo.except("enabled", "note"), data.fetch("home_promo")
      assert_equal shortcuts, data.fetch("home_shortcuts")
      [ read(page: 2), read(category_id: @root.id), read(@row.id), read(app: @b) ].each do |result|
        assert_empty result.slice("home_promo", "home_shortcuts")
      end
    end
    @a.update!(page_presentation: config.merge(home_shortcuts: { half_day_service_id: @row.id.to_s,
      agency: @branch.id, care: -1, family: @root.id }))
    assert_equal({ "family" => @root.id }, read.fetch("home_shortcuts"))
    @a.update!(page_presentation: config)
    @row.update!(rules: @row.rules.merge("sale_closed" => true))
    assert_equal shortcuts.except("half_day_service_id"), read.fetch("home_shortcuts")
    @home.update_column(:state, "disabled")
    data = read
    assert_equal shortcuts.slice("agency", "family"), data.fetch("home_shortcuts")
    refute data.key?("home_promo")
  end

  test "disabled common entries stay off and legacy bindings are read without being saved" do
    banner = { "enabled" => true, "service_id" => @row.id, "line_one" => "标题一", "line_two" => "标题二" }
    @a.update!(page_presentation: { appearance: "B", second_banner: banner,
      second_shortcuts: { half_day_service_id: @row.id } })
    assert_no_changes -> { @a.reload.attributes.slice("page_presentation", "lock_version") } do
      data = read
      assert_equal banner.except("enabled").merge("button" => "查看详情"), data.fetch("home_promo")
      assert_equal({ "half_day_service_id" => @row.id }, data.fetch("home_shortcuts"))
    end
    @a.update!(page_presentation: @a.page_presentation.merge("home_promo" => banner.merge("enabled" => false, "button" => "查看"),
      "home_shortcuts" => {}))
    data = read
    assert_equal({}, data.fetch("home_shortcuts"))
    refute data.key?("home_promo")
    assert_empty data.slice("second_banner", "second_shortcuts")
    assert_empty read(app: @b).slice("home_promo", "home_shortcuts")
  end

  test "saved home targets replace old client bindings without publishing history or changing other apps" do
    target = service("新项目", @home)
    old = { "enabled" => true, "service_id" => @row.id, "line_one" => "原项目", "line_two" => "旧标题", "button" => "详情" }
    promo = old.merge("service_id" => target.id, "line_one" => "新项目", "private" => "内部信息")
    slots = { "care" => @home.id, "family" => @root.id, "half_day_service_id" => target.id }
    config = { service_banner: old, second_banner: old, service_shortcuts: { care: @root.id },
      second_shortcuts: { agency: @root.id }, home_promo: promo, home_shortcuts: slots }
    legacy = %w[service_banner service_shortcuts second_banner second_shortcuts]
    @a.update!(page_presentation: config.merge(appearance: "A"))
    assert_equal({ "service_banner" => promo.except("enabled", "private"),
      "service_shortcuts" => slots.except("half_day_service_id") }, read.slice(*legacy))
    @a.update!(page_presentation: config.merge(appearance: "B"))
    assert_equal({ "second_banner" => promo.except("enabled", "private", "button"),
      "second_shortcuts" => slots.except("family") }, read.slice(*legacy))
    [ read(app: @b), read(page: 2), read(category_id: @home.id), read(@row.id) ].each do |data|
      assert_empty data.slice(*legacy)
    end
    @a.update!(page_presentation: config.merge(appearance: "C"))
    assert_empty read.slice(*legacy)
    @a.update!(page_presentation: config.merge(appearance: "B", home_promo: promo.merge("line_one" => "字" * 11)))
    data = read
    assert_equal target.id, data.dig("home_promo", "service_id")
    refute data.key?("second_banner")
    @home.update_column(:state, "disabled")
    %w[A B].each do |appearance|
      @a.update!(page_presentation: config.merge(appearance: appearance, home_shortcuts: { care: @home.id }))
      assert_empty read.slice(*legacy)
      @a.update!(page_presentation: config.merge(appearance: appearance, home_promo: {}, home_shortcuts: {}))
      assert_empty read.slice(*legacy)
      assert_equal old, @a.reload.page_presentation.fetch("service_banner")
    end
  end

  test "public list and detail share ordered first-level categories, price and explicitly public fields" do
    parent = service("全日陪诊", @root, sort: 2, recommend: true)
    other = service("上门陪护", @home, location_type: "home")
    Category.create!(kind: "plan", name: "private")
    Category.create!(kind: "service", state: "disabled", name: "private")
    assert_no_queries_match(/"users"|"user_apps"|"orders"|"pass_cards"|"active_storage_blobs"|\b(?:INSERT|UPDATE|DELETE)\b/i) do
      data = read
      assert_equal [ @area.id, nil, 1, false, 7 ], data.values_at("area_id", "category_id", "page", "has_more", "max_days")
      assert_equal [ [ @home.id, false ], [ @root.id, true ] ], data["categories"].map { |c| c.values_at("id", "on_homepage") }
      assert_equal [ other.id, parent.id, @row.id ], data["items"].pluck("id")
      items = read(category_id: @root.id)["items"]
      assert_equal [ parent.id, @row.id ], items.pluck("id")
      assert_equal [ false, true ], items.first.values_at("on_homepage", "recommend")
      assert_equal({ "id" => @row.id, "category_id" => @root.id, "name" => "半日陪诊", "price_cents" => 29800,
        "original_price_cents" => 32800, "advance_minutes" => 120, "duration_minutes" => 240, "location_type" => "hospital",
        "on_homepage" => true, "recommend" => false, "intro" => "协助办理手续", "tags" => "门诊陪同", "cover_url" => nil,
        "version" => 0 }, items.last)
      item = read(@row.id)["item"]
      assert_equal items.last, item.slice(*items.last.keys)
      assert_equal [ "会合", "请带就诊材料", "陪同就诊", "检查费", true ],
        item.values_at("steps", "notice", "included", "excluded", "requires_presence")
      assert_equal({ "unit_minutes" => 60, "unit_cents" => 5000 }, item["overtime"])
      assert_includes item["fee_notice"], "不垫付"
      assert_nil read(parent.id)["item"]["overtime"]
      assert_equal item, read(@row.id, area_id: @other.id, app: @b)["item"]
    end
    @row.update!(price: 29801)
    assert_equal 29801, read(@row.id)["item"]["price_cents"]
    assert_equal 29801, read["items"].last["price_cents"]
    @booking.update!(settings: {})
    assert_nil read["max_days"]
    assert_nil read(@row.id)["max_days"]
  end

  test "list and detail expose lock_version as version without leaking internal column name and track price updates" do
    other = service("全日陪诊", @root, sort: 2)
    assert_equal 0, @row.lock_version
    assert_equal 0, other.lock_version
    assert_no_queries_match(/"users"|"user_apps"|"orders"|"pass_cards"|"active_storage_blobs"|\b(?:INSERT|UPDATE|DELETE)\b/i) do
      list_items = read["items"]
      refute_includes response.body, "lock_version"
      assert_equal [ [ other.id, 29800, 0 ], [ @row.id, 29800, 0 ] ],
        list_items.map { |i| i.values_at("id", "price_cents", "version") }
      detail_item = read(@row.id)["item"]
      refute_includes response.body, "lock_version"
      assert_equal [ 29800, 0 ], detail_item.values_at("price_cents", "version")
      assert_not detail_item.key?("lock_version")
    end

    @row.update!(price: 29801)
    assert_equal 1, @row.reload.lock_version
    assert_equal [ [ other.id, 29800, 0 ], [ @row.id, 29801, 1 ] ],
      read["items"].map { |i| i.values_at("id", "price_cents", "version") }
    refute_includes response.body, "lock_version"
    assert_equal [ 29801, 1 ], read(@row.id)["item"].values_at("price_cents", "version")
    refute_includes response.body, "lock_version"
    assert_equal [ 29800, 0 ], read(other.id)["item"].values_at("price_cents", "version")

    @row.update!(price: 30800)
    assert_equal 2, @row.reload.lock_version
    assert_equal [ 30800, 2 ], read["items"].last.values_at("price_cents", "version")
    assert_equal [ 30800, 2 ], read(@row.id)["item"].values_at("price_cents", "version")
    assert_equal [ 30800, 2 ], read(@row.id, area_id: @other.id, app: @b)["item"].values_at("price_cents", "version")
  end

  test "WeChat GET requests may declare JSON without sending a body" do
    headers = { "CONTENT_TYPE" => "application/json" }
    assert_equal @row.id, read(headers: headers)["items"].first["id"]
    assert_equal @row.id, read(@row.id, headers: headers)["item"]["id"]
  end

  test "visibility precedes stable pagination, counts each item once, and checks every skill group" do
    disabled = Skill.create!(kind: 1, name: "已停用", enabled: false)
    enabled = Skill.create!(kind: 1, name: "在用", enabled: true)
    grouped = service("专项服务", @branch, sort: -1)
    grouped.update_columns(rules: { requires_presence: false })
    ServiceSkill.replace!(grouped, [ [ disabled.id, enabled.id ], [ enabled.id ] ])
    assert grouped.reload.bookable!
    assert_equal false, read(grouped.id)["item"]["requires_presence"]
    assert_equal [ grouped.id, @row.id ], read["items"].pluck("id")
    ServiceSkill.replace!(grouped, [ [ disabled.id, enabled.id ], [ disabled.id ] ])
    assert_raises(Catalog::Error) { grouped.reload.bookable! }
    unavailable(grouped)
    20.times { |i| service("项目#{i}", @branch, sort: 3) }
    page = read(category_id: @root.id)
    assert page["has_more"]
    rest = read(category_id: @root.id, page: 2)
    refute rest["has_more"]
    assert_equal [ 20, 1 ], [ page["items"].size, rest["items"].size ]
    assert_equal Service.where.not(id: grouped.id).order(:id).ids, (page["items"] + rest["items"]).pluck("id")
    assert_empty read(page: 3)["items"]
  end

  test "stopped sales do not affect pass redemption and stale links never open hidden services" do
    @row.update!(rules: @row.rules.merge("sale_closed" => true))
    assert @row.bookable!(redemption: true)
    unavailable(@row)
    @row.update!(enabled: false)
    assert_raises(Catalog::Error) { @row.bookable!(redemption: true) }
    unavailable(@row)
    @row.update!(deleted_at: Time.current)
    unavailable(@row)
    @row.update!(deleted_at: nil, enabled: true, rules: @row.rules.except("sale_closed"))
    @branch.update_column(:state, "disabled")
    unavailable(@row)
    @branch.update_column(:state, "active")
    @root.update_column(:state, "archived")
    unavailable(@row)
    assert_not_includes read["categories"].pluck("id"), @root.id
  end

  test "invalid inputs, stale area, inactive or nested category cannot broaden the result" do
    plan = Category.create!(kind: "plan", name: "套餐")
    [ @leaf.id, plan.id, 0, "", [ @root.id ], "1x", 2**63 ].each do |id|
      reject_query(422, "category_unavailable", category_id: id)
    end
    [ 0, -1, 1_000_001, "1.5", " 1", [ 2 ] ].each { |page| reject_query(400, "page_invalid", page: page) }
    reject_query(400, "invalid_query", redemption: true)
    reject_query(400, "invalid_query", @row.id, user_id: 1)
    reject_query(404, "service_unavailable", "12x")
    @area.update!(enabled: false)
    [ nil, @row.id ].each do |id|
      reject_query(422, "area_unavailable", id)
      reject_query(422, "area_unavailable", id, area_id: [ @other.id ])
      get path(id)
      assert_response :unprocessable_content
    end
  end

  test "optional authentication checks app, expiry and account without downgrading or disclosing personal data" do
    user = User.create!(platform: "wechat", nickname: "private", login_profile: { last_area_id: @other.id })
    identity = UserApp.create!(user: user, app: @a, openid: "private")
    auth = { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
    App.create!(provider: "wechat", app_type: "official_account", appid: "official", status: "active")
    App.create!(provider: "douyin", appid: "other", status: "active")
    [ nil, @row.id ].each do |id|
      assert_equal read(id), read(id, headers: auth)
      get path(id, @b.appid), params: { area_id: @area.id }, headers: auth
      assert_response :unauthorized
      get path(id), params: { area_id: @area.id }, headers: { "Authorization" => "invalid" }
      assert_response :unauthorized
      travel 31.days do
        get path(id), params: { area_id: @area.id }, headers: auth
        assert_response :unauthorized
        assert_equal "session_expired", response.parsed_body["code"]
      end
      %w[other official missing].each do |appid|
        get path(id, appid), params: { area_id: @area.id }
        assert_response :not_found
      end
    end
    assert_equal @other.id, user.reload.login_profile["last_area_id"]
    user.update!(status: "disabled")
    get path(@row.id), params: { area_id: @area.id }, headers: auth
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]
    @a.update!(status: "disabled")
    get path(nil), params: { area_id: @area.id }
    assert_response :forbidden
    assert_equal "disabled", response.parsed_body["status"]
  end

  test "invalid nested display fields cannot smuggle private metadata" do
    @row.update!(details: { tags: { attachment_id: "private" }, notice: [ "private" ], homepage: "private" },
      rules: @row.rules.merge("overtime" => { unit_minutes: 30, unit_cents: "private" }))
    item = read(@row.id)["item"]
    assert_equal [ nil, nil, nil, false ], item.values_at("tags", "notice", "overtime", "on_homepage")
  end

  test "both reads share the same public limit per app and client" do
    counters = ActiveSupport::Cache::MemoryStore.new
    store = Api::MiniProgram::ServicesController.cache_store
    store.define_singleton_method(:increment) { |key, *args, **options| counters.increment(key, *args, **options) }
    ip = "192.0.2.42"
    counters.write("rate-limit:api/mini_program/services:#{@a.id}:#{ip}", 599)
    read(headers: { "REMOTE_ADDR" => ip })
    get path(@row.id), params: { area_id: @area.id }, headers: { "REMOTE_ADDR" => ip }
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
    read(@row.id, app: @b, headers: { "REMOTE_ADDR" => ip })
  ensure
    store&.singleton_class&.remove_method(:increment)
  end

  test "public covers bind the current app, area, service and attachment and respect the new sale scope" do
    other = service("取报告", @home)
    @row.image.attach(fixture_file_upload("storage.png", "image/png"))
    other.image.attach(@row.image.blob)
    url = read(@row.id).fetch("item").fetch("cover_url")
    assert_equal url, read["items"].find { |item| item["id"] == @row.id }["cover_url"]
    assert_equal "http://www.example.com", url.split("/api/").first
    refute_includes url, @row.image.blob.key
    refute_includes url, "storage.png"
    get url
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "image/png", response.media_type
    assert_equal @row.image.download, response.body.b
    get url, headers: { "Authorization" => "Bearer expired" }
    assert_response :unauthorized
    get url.sub(@a.appid, @b.appid)
    assert_response :not_found
    get url.sub("area_id=#{@area.id}", "area_id=#{@other.id}")
    assert_response :not_found
    get url.sub("/services/#{@row.id}/", "/services/#{other.id}/")
    assert_response :not_found
    get url + "&target=elsewhere"
    assert_response :bad_request

    @row.image.attach(fixture_file_upload("cover.jpg", "image/jpeg"))
    get url
    assert_response :not_found
    fresh = read(@row.id)["item"]["cover_url"]
    get fresh
    assert_response :ok
    assert_equal "image/jpeg", response.media_type
    @area.update!(enabled: false)
    get fresh
    assert_response :unprocessable_content
    @area.update!(enabled: true)
    @branch.update_columns(state: "disabled")
    get fresh
    assert_response :not_found
    @branch.update_columns(state: "active")
    @row.update!(rules: @row.rules.merge("sale_closed" => true))
    get fresh
    assert_response :not_found
    @row.update!(rules: @row.rules.merge("sale_closed" => false), enabled: false)
    get fresh
    assert_response :not_found
    @row.update!(enabled: true)
    @row.image.detach
    get fresh
    assert_response :not_found
    assert_nil read(@row.id)["item"]["cover_url"]
    @a.update!(status: "disabled")
    get fresh
    assert_response :forbidden
  end

  test "cover attachments and blobs are preloaded for the whole page" do
    4.times do |index|
      row = service("陪诊#{index}", @home)
      row.image.attach(fixture_file_upload("storage.png", "image/png"))
    end
    assert_queries_match(/FROM "active_storage_attachments"/i, count: 1) do
      assert_queries_match(/FROM "active_storage_blobs"/i, count: 1) do
        assert_equal 4, read["items"].count { |row| row["cover_url"] }
      end
    end
  end

  private

  def service(name, category, rules: {}, **values)
    Service.create!(name: name, category: category, duration: 240, price: 29800, enabled: true, note: "private",
      rules: { requires_presence: true, no_skill_required: true }.merge(rules), **values)
  end

  def path(id, appid = @a.appid)
    id ? api_mini_program_service_path(appid, id) : api_mini_program_services_path(appid)
  end

  def read(id = nil, area_id: @area.id, app: @a, headers: {}, **query)
    get path(id, app.appid), params: query.merge(area_id: area_id), headers: headers
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_includes response.body, "private"
    response.parsed_body
  end

  def reject_query(status, code, id = nil, **query)
    get path(id), params: { area_id: @area.id }.merge(query)
    assert_response status
    assert_equal code, response.parsed_body["code"]
  end

  def unavailable(row)
    assert_not_includes read["items"].pluck("id"), row.id
    reject_query(404, "service_unavailable", row.id)
  end
end
