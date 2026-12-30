require "test_helper"
require_relative "../support/marketing_setup"

class AdminListFiltersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include MarketingSetup

  setup do
    setup_marketing("product")
    sign_in @actor
    App.create!(provider: "wechat", app_type: "official_account", appid: "filters", nickname: "测试公众号", status: "disabled")
  end

  teardown { restore_marketing }

  test "sidebar lists share keyword, date and action controls and reset to their default URLs" do
    dated = [ admins_payment_records_path, admins_refund_records_path, admins_point_flows_path, admins_system_logs_path ]
    paths = dated + [
      admins_users_path, admins_apps_path, admins_channel_qrcodes_path, admins_administrators_path, admins_areas_path, admins_hospitals_path,
      admins_categories_path, admins_point_accounts_path, admins_membership_levels_path, admins_membership_roster_path,
      admins_offers_path("coupon"), admins_benefits_path("coupon"), admins_offers_path("plan"), admins_benefits_path("plan")
    ]
    paths.each do |path|
      get path
      assert_response :success
      assert_select "main.page-body > .container-xl.px-3", count: 1
      assert_select "form.list-search .list-search-actions a", count: 0
      filters = {}
      filters[:q] = "test" unless path == admins_system_logs_path
      filters[:date_range] = "2026-12-01 – 2026-12-31" if dated.include?(path)
      get path, params: filters
      assert_response :success
      assert_select ".card-header > form.list-search.d-flex.flex-wrap.w-100[role=search]", count: 1 do
        assert_select ".list-keyword > input[type=search][name=q]:not([size])", count: filters.key?(:q) ? 1 : 0
        assert_select ".list-date > .input-group > label + .input-icon > input[name=date_range]", count: dated.include?(path) ? 1 : 0
        assert_select ".list-date .admin-date > .input-icon-addon svg", count: dated.include?(path) ? 1 : 0
        assert_select ".list-search-actions button[type=submit]", text: "搜索"
        assert_select ".list-search-actions a[href=?]", path, text: "重置筛选"
        assert_select ".list-search-actions a svg", count: 1
        assert_select ".list-keyword.col-sm-2, .list-date.col-sm-3", count: 0
      end
    end
  end

  test "short choices use filter links and leave the audit log grid intact" do
    get admins_point_flows_path
    assert_select "nav[aria-label=变动类型] a", count: Points::KINDS.size + 1
    assert_select "nav[aria-label=来源应用] a[href=?]", admins_point_flows_path(app_id: @origin_app.id)
    assert_select ".list-search select", count: 0
    %w[coupon plan].each do |kind|
      get admins_benefits_path(kind)
      assert_select "nav.nav-pills a.active[aria-current=page]", text: "全部", count: 2
      assert_select "nav[aria-label=来源应用] a[href=?]", admins_benefits_path(kind, app_id: @origin_app.id)
      assert_select ".list-search select", count: 0
    end
    get admins_membership_roster_path
    assert_select "nav[aria-label=当前等级] a.active", text: "当前会员"
    assert_select "nav[aria-label=当前等级] a[href=?]", admins_membership_roster_path(level: "basic"), text: /已回到/
    assert_select ".list-search select", count: 0
    get admins_operation_logs_path, params: { status: "success" }
    assert_select "form.list-search", count: 0
    assert_select "form.row .col-xl-auto.operation-log-date .list-date", count: 1 do
      assert_select "input[name=date_range]", count: 1
    end
    assert_select "form.row a[href=?]", admins_operation_logs_path, text: "重置筛选"
  end

  test "status links keep the other filters, restart pagination and carry the choice into search" do
    [
      [ admins_categories_path, { kind: "service" }, :state, "archived" ],
      [ admins_skills_path, { kind: "2" }, :state, "disabled" ],
      [ admins_services_path, { category_id: @category.id }, :state, "paused" ],
      [ admins_offers_path("coupon"), {}, :status, "active" ],
      [ admins_offers_path("plan"), { category_id: @plan_category.id }, :status, "disabled" ],
      [ admins_benefits_path("coupon"), { app_id: @origin_app.id }, :state, "held" ],
      [ admins_benefits_path("plan"), { app_id: @origin_app.id }, :state, "paid" ]
    ].each do |path, extra, key, value|
      filters = extra.merge(q: "日常")
      get path, params: filters.merge(page: 1)
      assert_response :success
      choices = css_select("nav.nav-pills a").index_by { |link| Rack::Utils.parse_nested_query(URI(link["href"]).query)[key.to_s] }
      url = choices.fetch(value)["href"]
      assert_equal filters.merge(key => value).to_query, URI(url).query
      get url
      assert_response :success
      assert_select "nav.nav-pills a.active[aria-current=page][href=?]", url
      assert_select ".list-search select[name=?]", key.to_s, count: 0
      assert_select ".list-search input[type=hidden][name=?][value=?]", key.to_s, value
      assert_select ".list-search input[name=q][value=日常]"
      # The category purpose is a required scope, so reset keeps it.
      reset = path == admins_categories_path ? admins_categories_path(extra) : path
      assert_select ".list-search-actions a[href=?]", reset, text: "重置筛选"
      assert_select "nav.nav-pills a[href=?]", "#{path}?#{filters.to_query}", text: "全部"
    end
  end

  test "service categories follow the selected branch and keep only the deepest filter in links" do
    visit = Category.create!(kind: "service", name: "就医陪诊")
    care = Category.create!(kind: "service", name: "居家照护")
    child = Category.create!(kind: "service", name: "复诊陪同", parent: visit)
    other = Category.create!(kind: "service", name: child.name, parent: care)
    leaf = Category.create!(kind: "service", name: "专科复诊", parent: child)
    filters = { state: "selling", q: "复诊" }

    get admins_services_path, params: filters
    assert_response :success
    assert_select "nav[aria-label=服务分类] a", count: 3
    assert_select "nav[aria-label=服务分类] a.active", text: "全部"
    assert_select "nav[aria-label=二级分类]", count: 0

    get admins_services_path, params: filters.merge(category_id: visit.id)
    assert_select "nav[aria-label=二级分类] a.active", text: "全部"
    assert_select "nav[aria-label=二级分类] a[href=?]", admins_services_path(filters.merge(category_id: child.id)), text: child.name
    assert_select "nav[aria-label=二级分类] a[href=?]", admins_services_path(filters.merge(category_id: other.id)), count: 0
    assert_select "nav[aria-label=三级分类]", count: 0

    get admins_services_path, params: filters.merge(category_id: leaf.id, page: 1)
    assert_response :success
    [ visit, child, leaf ].each do |row|
      assert_select "nav.nav-pills a.active[aria-current=page][href=?]", admins_services_path(filters.merge(category_id: row.id)), text: row.name
    end
    assert_select "nav[aria-label=服务分类] a[href=?]", admins_services_path(filters), text: "全部"
    assert_select "nav[aria-label=三级分类] a[href=?]", admins_services_path(filters.merge(category_id: child.id)), text: "全部"
    assert_select "nav[aria-label=四级分类]", count: 0
    assert_select "form.list-search input[name=category_id][value=?]", leaf.id.to_s, count: 1
    assert_select ".list-search-actions a[href=?]", admins_services_path, text: "重置筛选"
  end

  test "service list updates keep the same filtered rows and fill unused space only when empty" do
    parent = Category.create!(kind: "service", name: "到院陪诊")
    child = Category.create!(kind: "service", name: "口腔复诊", parent: parent)
    item = Service.create!(name: "口腔复诊陪同", category: child, price: 16800, duration: 120,
      location_type: "hospital", enabled: true, sort: 1, rules: { "no_skill_required" => true, "requires_presence" => true })
    filters = { state: "selling", category_id: parent.id, q: "口腔" }

    [ false, true ].each do |xhr|
      get admins_services_path, params: filters, xhr: xhr
      assert_response :success
      assert_select "main.page-body .container-xl.flex-fill", count: xhr ? 0 : 1
      assert_select "#service-directory .card.flex-fill", count: 0
      assert_select "#service-directory tbody tr", count: 1
      assert_select "#service-directory a[href=?]", admins_service_path(item, filters), text: item.name
      assert_select "nav[aria-label=二级分类] .active", text: "全部"

      get admins_services_path, params: filters.merge(state: "closed"), xhr: xhr
      assert_response :success
      assert_select "#service-directory.flex-fill .card.flex-fill .empty.flex-fill[role=status]", text: /暂无符合条件的服务/
      assert_select "#service-directory thead, #service-directory .pagination", count: 0
      assert_select "#service-directory .list-search input[name=q][value=口腔]"
      assert_select "#service-directory .list-search-actions a[href=?]", admins_services_path, text: "重置筛选"
    end
  end

  test "service categories switch to search only above twenty choices at the same level" do
    names = %w[就医陪诊 专科陪诊 检查陪同 住院陪护 异地就医 院内代办 儿童就诊 长者就诊 术后随访 康复陪同 体检陪同 出院协助 居家照护 日间手术 产检陪同 取送服务 复诊随访 远程协助 急诊陪护 入院协助 病案复印]
    parent = Category.create!(kind: "service", name: "门诊服务")
    filters = { state: "selling", q: "门诊" }
    names.first(20).each.with_index(1) do |name, count|
      child = Category.create!(kind: "service", name: name, parent: parent)
      next unless [ 15, 16, 20 ].include?(count)

      get admins_services_path, params: filters.merge(category_id: child.id)
      assert_response :success
      assert_select "nav[aria-label=服务分类] a", count: 2
      assert_select "nav[aria-label=二级分类] a", count: count + 1
      assert_select "nav[aria-label=二级分类] a.active", text: name
      assert_select "select[aria-label=二级分类]", count: 0
    end

    leaf = Category.create!(kind: "service", name: names.last, parent: parent)
    names.first(20).each { |name| Category.create!(kind: "service", name: name) }
    get admins_services_path, params: filters.merge(category_id: leaf.id)
    assert_response :success
    selects = css_select("select[data-filter-links][data-enhanced-select=search]")
    assert_equal 2, selects.map { |node| node["id"] }.uniq.size
    assert_select "select[aria-label=服务分类] option[selected]", text: parent.name
    assert_select "select[aria-label=二级分类]" do
      assert_select "option", count: 22
      assert_select "option[selected]", text: leaf.name
      assert_select "option[value=?]", admins_services_path(filters.merge(category_id: parent.id)), text: "全部"
    end
    assert_select "nav[aria-label=服务状态] a.active", text: "正常销售"
  end

  test "plan categories reveal direct children by level and keep the current filters" do
    parent = Category.create!(kind: "plan", name: "门诊复诊次卡")
    child = Category.create!(kind: "plan", name: "专科长期随访", parent: parent)
    leaf = Category.create!(kind: "plan", name: "心血管专科随访", parent: child)
    other = Category.create!(kind: "plan", name: "半日陪诊")
    twin = Category.create!(kind: "plan", name: "专科长期随访", parent: other)
    filters = { q: "随访", status: "active" }
    nested, apart = [ [ "随访深层卡", leaf ], [ "随访单次卡", other ] ].map { |name, row| offer("plan", name: name, category_id: row.id.to_s) }
    { parent => nested, child => nested, leaf => nested, other => apart }.each do |category, row|
      get admins_offers_path("plan"), params: filters.merge(category_id: category.id)
      assert_select "#offer-directory tbody tr", count: 1
      assert_select "#offer-directory a[href=?]", edit_admins_offer_path("plan", row, filters.merge(category_id: category.id))
    end
    get admins_offers_path("plan"), params: filters
    assert_response :success
    assert_select "nav[aria-label=套餐分类] a.active", text: "全部"
    assert_select "nav[aria-label=套餐分类] a", count: 4
    assert_select "nav[aria-label=二级分类]", count: 0
    get admins_offers_path("plan"), params: filters.merge(category_id: leaf.id, page: 1)
    assert_response :success
    assert_select "#offer-directory[data-category-directory=status]"
    assert_select "nav[aria-label=套餐分类] a.active[href=?]", admins_offers_path("plan", filters.merge(category_id: parent.id)), text: parent.name
    assert_select "nav[aria-label=套餐分类] a[href=?]", admins_offers_path("plan", filters), text: "全部"
    assert_select "nav[aria-label=二级分类] a.active", text: child.name
    assert_select "nav[aria-label=二级分类] a[href=?]", admins_offers_path("plan", filters.merge(category_id: parent.id)), text: "全部"
    assert_select "nav[aria-label=三级分类] a.active[href=?]", admins_offers_path("plan", filters.merge(category_id: leaf.id)), text: leaf.name
    assert_select "nav[aria-label=三级分类] a[href=?]", admins_offers_path("plan", filters.merge(category_id: child.id)), text: "全部"
    assert_select "nav[aria-label=四级分类]", count: 0
    assert_select "form.list-search input[name=category_id][value=?]", leaf.id.to_s, count: 1
    assert_select ".list-search-actions a[href=?]", admins_offers_path("plan"), text: "重置筛选"
    assert_select "script[src*='service_filters']", count: 1
    get admins_offers_path("plan"), params: { category_id: twin.id }
    assert_select "nav[aria-label=套餐分类] a.active", text: other.name
    assert_select "nav[aria-label=二级分类] a.active[href=?]", admins_offers_path("plan", category_id: twin.id), text: twin.name
    assert_select "nav[aria-label=三级分类]", count: 0
    get admins_offers_path("coupon")
    assert_response :success
    assert_select "[data-category-directory], script[src*='service_filters']", count: 0
  end
  test "twenty plan categories use links and a twenty first keeps context in searchable choices" do
    names = %w[门诊陪诊 检查陪同 复诊随访 住院陪护 异地就医 院内代办 代取报告 代取药品 儿童就诊 长者就诊 术后随访 康复陪同 体检陪同 出院协助 居家照护 日间手术 产检陪同 取送服务 远程协助]
    category = names.map { |name| Category.create!(kind: "plan", name: name) }.last
    filters = { q: "门诊", status: "active" }
    selected = filters.merge(category_id: category.id)
    get admins_offers_path("plan"), params: selected.merge(page: 1)
    assert_response :success
    assert_select "nav[aria-label=套餐分类] a", count: 21
    assert_select "nav[aria-label=套餐分类] a.active[href=?]", admins_offers_path("plan", selected), text: category.name
    assert_select "nav[aria-label=套餐分类] a[href=?]", admins_offers_path("plan", filters), text: "全部"
    assert_select "form.list-search input[name=category_id][value=?]", category.id.to_s
    Category.create!(kind: "plan", name: "家庭陪同")
    get admins_offers_path("plan"), params: selected
    assert_response :success
    assert_select "nav[aria-label=套餐分类]", count: 0
    assert_select "select[data-filter-links][data-enhanced-select=search][aria-label=套餐分类]" do
      assert_select "option", count: 22
      assert_select "option[selected][value=?]", admins_offers_path("plan", selected), text: category.name
      assert_select "option[value=?]", admins_offers_path("plan", filters), text: "全部"
    end
    assert_select "script[src*='enhanced_select']", count: 1
    assert_select "nav[aria-label=方案状态] a.active", text: "启用"
  end
  test "switching app retains date and type, and preserves the original personal benefit scope" do
    filters = { q: "周", kind: "hold", date_range: "2026-12-01 – 2026-12-31" }
    get admins_point_flows_path, params: filters
    path = admins_point_flows_path(filters.merge(app_id: @origin_app.id))
    assert_select "nav[aria-label=来源应用] a[href=?]", path
    get path
    assert_select "input[name=kind][value=hold]"
    assert_select "input[name=app_id][value=?]", @origin_app.id.to_s
    assert_select "input[name=date_range][value=?]", filters[:date_range]
    %w[coupon plan].each do |kind|
      scope = { owner: @user.id, back: { page: 2 }, q: "周" }
      get admins_benefits_path(kind), params: scope
      assert_select "nav[aria-label=来源应用] a[href=?]", admins_benefits_path(kind, scope.merge(app_id: @origin_app.id))
    end
  end

  test "category scope is mandatory and skill type is optional" do
    get admins_categories_path, params: { kind: "service", state: "active" }
    assert_select "nav[aria-label=分类用途] a", text: "全部", count: 0
    assert_select "nav[aria-label=分类用途] a[href=?]", admins_categories_path(kind: "plan", state: "active"), text: "套餐"
    assert_select ".list-search input[type=hidden][name=kind][value=service]"
    get admins_skills_path, params: { kind: 2, state: "disabled" }
    assert_select "nav[aria-label=类型] a.active", text: "资质"
    assert_select "nav[aria-label=类型] a[href=?]", admins_skills_path(state: "disabled"), text: "全部"
    assert_select ".list-search input[type=hidden][name=kind][value='2']"
  end

  test "benefit status links preserve owner and offer return contexts" do
    owner = { owner: @user.id, back: { page: 2 } }
    origin = { origin: { from: "offers", q: "春季", page: 3 }, offer_id: 42 }
    [ owner, origin ].each do |scope|
      get admins_benefits_path("coupon", scope.merge(page: 2, state: "expired"))
      assert_response :success
      assert_select "nav.nav-pills a[href=?]", admins_benefits_path("coupon", scope.merge(state: "available")), text: "可用"
      assert_select "nav.nav-pills a[href=?]", admins_benefits_path("coupon", scope), text: "全部"
    end
  end

  test "reset keeps personal benefit scope and clears nondefault page link selections" do
    get admins_benefits_path("coupon", owner: @user.id, q: "test", back: { page: 2 })
    assert_select ".list-search-actions a[href=?]", admins_benefits_path("coupon", owner: @user.id, back: { page: 2 }), text: "重置筛选"

    get admins_page_links_path
    assert_select "a", text: "重置筛选", count: 0
    [ { position: "profile_menu" }, { app_id: @origin_app.id } ].each do |filters|
      get admins_page_links_path, params: filters
      assert_select "a[href=?]", admins_page_links_path, text: "重置筛选"
    end
  end
end
