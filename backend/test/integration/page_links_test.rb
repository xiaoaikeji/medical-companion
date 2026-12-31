require "test_helper"

class PageLinksTest < ActionDispatch::IntegrationTest
  test "each location inherits independently and an entirely disabled override stays empty" do
    sign_in_as("super_admin")
    first = App.create!(provider: "wechat", appid: "wx-page-a", nickname: "App A", status: "auditing")
    second = App.create!(provider: "wechat", appid: "wx-page-b", nickname: "App B", status: "active")
    common_one = create_banner("通用一")
    common_two = create_banner("通用二")
    menu_items = %w[常见问题 意见反馈 联系我们].map { |name| Link.create!(position: "profile_menu", name:).id }

    get admins_page_links_path(app_id: first.id)
    assert_select ".card-header .badge", text: "跟随通用"
    assert_select "table tbody a", text: "编辑", count: 0
    override = create_banner("专属轮播", app: first)

    first_config = config(first)
    assert_equal "auditing", first_config.fetch("status")
    assert_equal "App A", first_config.fetch("nickname")
    banner = first_config.dig("links", "home_banner").sole
    assert_equal override.id, banner.fetch("id")
    assert_equal menu_items, ids(first_config, "profile_menu")
    second_config = config(second)
    assert_equal [ common_one.id, common_two.id ], ids(second_config, "home_banner")
    assert_equal menu_items, ids(second_config, "profile_menu")

    image_path = URI.parse(banner.fetch("image_url")).path
    get image_path
    assert_response :ok
    assert_equal "image/png", response.media_type
    get image_path.sub(first.appid, second.appid)
    assert_response :not_found

    patch admins_page_link_path(common_two), params: { link: { name: "调整轮播", link_type: "none", sort_order: -1 } }
    assert_response :see_other
    assert_equal [ override.id ], ids(config(first), "home_banner")
    assert_equal [ common_two.id, common_one.id ], ids(config(second), "home_banner")
    assert_equal "调整轮播", json_response.dig("links", "home_banner", 0, "name")

    delete admins_app_path(first)
    assert_redirected_to admins_app_path(first)
    assert_equal first.id, override.reload.app_id
    assert_match(/专属页面配置/, flash[:alert])

    patch status_admins_page_link_path(override), params: { status: "disabled" }
    assert_response :see_other
    assert_empty ids(config(first), "home_banner")
    assert_equal menu_items, ids(json_response, "profile_menu")
    assert_equal [ common_two.id, common_one.id ], ids(config(second), "home_banner")
    get image_path
    assert_response :not_found

    patch status_admins_page_link_path(override), params: { status: "active" }
    assert_response :see_other
    assert_equal [ override.id ], ids(config(first), "home_banner")
    get admins_page_links_path(app_id: first.id)
    assert_select ".card-header .badge", text: "使用专属配置"
    assert_includes css_select("#delete_link_#{override.id}-confirmation-description").text, "删除后，此位置将恢复通用配置"
    assert_no_difference "Link.count" do
      delete admins_page_link_path(override)
      assert_match(/重新确认/, flash[:alert])
    end
    delete admins_page_link_path(override), params: { restore_shared: "1" }
    assert_response :see_other
    assert_equal [ common_two.id, common_one.id ], ids(config(first), "home_banner")
    assert_equal menu_items, ids(json_response, "profile_menu")
    assert_equal %w[link.create link.disable link.enable link.destroy], Log.where(target_type: "Link", target_id: override.id, status: "success").order(:id).pluck(:action)
    assert_equal %w[link.create link.reorder link.update], Log.where(target_type: "Link", target_id: common_two.id).order(:id).pluck(:action)

    route = Link.create!(position: "profile_menu", name: "在线咨询", link_type: "contact", app: first)
    assert_equal [ route.id ], ids(config(first), "profile_menu")
    patch status_admins_page_link_path(route), params: { status: "disabled" }
    assert_empty ids(config(first), "profile_menu")
    assert_equal menu_items, ids(config(second), "profile_menu")
    first.update!(status: "disabled")
    get api_app_configuration_path(first.provider, first.appid)
    assert_response :forbidden
    assert_equal({ "provider" => "wechat", "appid" => first.appid, "nickname" => "App A", "status" => "disabled" }, json_response)
    assert_equal [ common_two.id, common_one.id ], ids(config(second), "home_banner")
    first.update!(status: "active")
    assert_equal [ common_two.id, common_one.id ], ids(config(first), "home_banner")
    douyin = App.create!(provider: "douyin", appid: "tt-page-a", status: "active")
    assert_equal({ "home_banner" => [], "profile_menu" => [], "staff_menu" => [] }, config(douyin).fetch("links"))
  end

  test "staff menus and built-in account actions stay restricted, unique and independently overridden" do
    sign_in_as("super_admin")
    app = App.create!(provider: "wechat", appid: "wx-menu-a", status: "active")
    other = App.create!(provider: "wechat", appid: "wx-menu-b", status: "active")

    post admins_page_links_path(position: "profile_menu"), params: { link: { link_type: "logout" } }
    assert_response :see_other
    post admins_page_links_path(position: "profile_menu"),
      params: { link: { name: "改名", link_type: "settings", url: "/pages/ucenter/feedback", sort_order: 9 } }
    assert_response :see_other
    post admins_page_links_path(position: "profile_menu"), params: { link: { link_type: "bind_phone", sort_order: 1 } }
    assert_response :see_other
    rows = config(app).dig("links", "profile_menu")
    assert_equal %w[bind_phone settings logout], rows.pluck("link_type")
    assert_equal %w[绑定手机号 账号设置 退出登录], rows.pluck("name")
    assert rows.all? { |row| row["url"].nil? && row["params"] == {} && row["image_url"].nil? }

    assert_no_difference "Link.count" do
      post admins_page_links_path(position: "profile_menu"), params: { link: { link_type: "logout" } }
      assert_response :unprocessable_content
      %w[home_banner staff_menu].each do |position|
        post admins_page_links_path(position:), params: { link: { name: "越权", link_type: "logout" } }
        assert_response :unprocessable_content
      end
      %w[page tab].each do |type|
        url = type == "page" ? "/pages/ucenter/feedback" : "/pages/ucenter/index"
        post admins_page_links_path(position: "staff_menu"), params: { link: { name: "页面", link_type: type, url:, sort_order: 0 } }
        assert_response :unprocessable_content
      end
    end
    refute Link.new(position: "profile_menu", name: "改名", link_type: "settings").valid?

    shared = Link.create!(position: "staff_menu", name: "客服", link_type: "contact")
    Link.create!(position: "staff_menu", name: "停用专属", app:, status: "disabled")
    assert_empty ids(config(app), "staff_menu")
    assert_equal 3, ids(config(app), "profile_menu").size
    assert_equal [ shared.id ], ids(config(other), "staff_menu")

    Link.create!(position: "profile_menu", name: "账号设置", link_type: "settings", app:)
    assert_equal %w[settings], config(app).dig("links", "profile_menu").pluck("link_type")
    assert_equal %w[bind_phone settings logout], config(other).dig("links", "profile_menu").pluck("link_type")

    # A row that bypassed validation still never reaches the staff client.
    shared.update_columns(link_type: "page", url: "/pages/ucenter/feedback")
    assert_empty ids(config(other), "staff_menu")
  end

  test "appearance and navigation belong to the selected WeChat app across appearances" do
    first = App.create!(provider: "wechat", appid: "wx-first-appearance", status: "active")
    second = App.create!(provider: "wechat", appid: "wx-second-appearance", status: "active")
    menu = Link.create!(position: "profile_menu", name: "通用菜单")
    sign_in_as("super_admin")
    get admins_page_links_path
    assert_select "form input[name='presentation[appearance]']", count: 0
    get admins_page_links_path(app_id: first.id, position: "profile_menu")
    assert_select "nav[aria-label=小程序设置] a[href=?]", admins_mini_program_appearance_path(app_id: first.id, position: "profile_menu"), text: "外观设置"
    get admins_mini_program_appearance_path(app_id: first.id)
    assert_select "#sidebar-menu a[aria-current=page]", text: "小程序设置"
    assert_select "nav[aria-label=小程序设置] a.active[aria-current=page]", text: "外观设置"
    assert_select "nav[aria-label=小程序] a[href=?]", admins_mini_program_appearance_path(app_id: second.id)
    assert_select "form[action=?]", admins_app_page_presentation_path(first) do
      assert_select "input[type=radio][value=A][checked]"
      assert_select ".nav-segmented[role=radiogroup]", count: 7
      assert_select "section.card", count: 2
      assert_select "button[type=submit]", count: 1
      assert_select "#user-navigation [role=group]", count: 5
      assert_select "input[name*='[url]'],input[name*='[icon]'],input[name*='[link_type]']", count: 0
      assert_select "input[type=checkbox], #user-navigation input[type=hidden][name$='[enabled]']", count: 0
      %w[home service order profile people].each do |key|
        assert_select "input[type=radio][name='presentation[tabs][#{key}][enabled]']", count: 2
        assert_select "input[name='presentation[tabs][#{key}][enabled]'][checked][value=?]", key.in?(%w[home profile]) ? "1" : "0"
      end
    end

    defaults = config(first)
    assert_equal "A", defaults["appearance"]
    assert_equal %w[home profile], defaults.fetch("tab_bar").pluck("icon")
    input = MiniProgramPresentation.for(first).settings.except("staff_tabs")
    input["tabs"].each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" }
    input["tabs"]["profile"].merge!("label" => "个人中心", "sort_order" => "0")
    input["tabs"]["home"]["sort_order"] = "2"
    input.merge!("appearance" => "B", "lock_version" => first.lock_version)
    path = admins_app_page_presentation_path(first, position: "profile_menu")
    patch path, params: { presentation: input }
    assert_redirected_to admins_mini_program_appearance_path(app_id: first.id, position: "profile_menu")
    follow_redirect!
    assert_select "nav[aria-label=小程序设置] a[href=?]", admins_page_links_path(app_id: first.id, position: "profile_menu"), text: "页面配置"
    assert_select "input[type=radio][value=B][checked]"
    assert_select "input#profile-label[value='个人中心']"
    assert_select "input[type=radio][name='presentation[tabs][people][enabled]'][value='0'][checked]"
    result = config(first)
    assert_equal "B", result["appearance"]
    assert_equal [
      { "label" => "个人中心", "url" => "/pages/ucenter/index", "link_type" => "tab", "icon" => "profile" },
      defaults.fetch("tab_bar").first
    ], result["tab_bar"]
    assert_equal [ menu.id ], ids(result, "profile_menu")
    assert_equal defaults.values_at("appearance", "tab_bar", "links"), config(second).values_at("appearance", "tab_bar", "links")

    patch path, params: { presentation: input.merge("appearance" => "A") }
    assert_match(/已变更/, flash[:alert])
    assert_equal "B", config(first)["appearance"]
    input.merge!("appearance" => "C", "lock_version" => first.reload.lock_version)
    patch path, params: { presentation: input }
    assert_response :see_other
    assert_equal [ "C", result["tab_bar"], result["links"] ], config(first).values_at("appearance", "tab_bar", "links")
    assert_equal "A", config(second)["appearance"]
    input.merge!("appearance" => "A", "lock_version" => first.reload.lock_version)
    patch path, params: { presentation: input }
    assert_response :see_other
    assert_equal [ "A", result["tab_bar"], result["links"] ], config(first).values_at("appearance", "tab_bar", "links")

    input["lock_version"] = first.reload.lock_version
    input["tabs"].each_value { |row| row["enabled"] = "0" }
    patch path, params: { presentation: input }
    assert_response :unprocessable_content
    assert_select "[role=alert]", /至少显示一个/
    assert_equal result["tab_bar"], config(first)["tab_bar"]
    assert_equal 3, Log.where(action: "app.page_presentation", target_type: "App", target_id: first.id).count
  end

  test "the optional people page preserves legacy settings and is scoped to the app" do
    legacy_tabs = {
      "home" => { "label" => "服务首页", "enabled" => true, "sort_order" => 4 },
      "profile" => { "label" => "个人中心", "enabled" => false, "sort_order" => 20 }
    }
    app = App.create!(provider: "wechat", appid: "wx-legacy-menu", status: "active",
      page_presentation: { "appearance" => "B", "tabs" => legacy_tabs })
    other = App.create!(provider: "wechat", appid: "wx-default-menu", status: "active")
    sign_in_as("super_admin")
    assert_no_changes -> { app.reload.attributes.slice("page_presentation", "lock_version") } do
      get admins_mini_program_appearance_path(app_id: app.id)
      assert_response :ok
      assert_select "input#people-label[value='陪诊师']"
      assert_select "input#people-order[value='15']"
      assert_select "[role=radiogroup][aria-label='陪诊师入口'] input[value='0'][checked] + label", text: "隐藏"
      current = config(app)
      assert_equal "B", current["appearance"]
      assert_equal %w[服务首页], current["tab_bar"].pluck("label")
    end

    form_tabs = legacy_tabs.deep_dup
    form_tabs.each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" }
    path = admins_app_page_presentation_path(app)
    save = ->(rows) do
      patch path, params: { presentation: { appearance: "B", lock_version: app.reload.lock_version, tabs: rows } }
      assert_redirected_to admins_mini_program_appearance_path(app_id: app.id)
    end
    save.call(form_tabs.merge("people" => { "label" => "陪诊师", "enabled" => "1", "sort_order" => "15" },
      "profile" => form_tabs["profile"].merge("enabled" => "1")))
    result = config(app)["tab_bar"]
    assert_equal %w[home people profile], result.pluck("icon")
    assert_equal({ "label" => "陪诊师", "url" => "/pages/people/index", "link_type" => "page", "icon" => "people" }, result.second)
    assert_equal %w[home profile], config(other)["tab_bar"].pluck("icon")

    save.call(form_tabs.merge("people" => { "label" => "找陪诊师", "enabled" => "1", "sort_order" => "0" }))
    save.call(form_tabs)
    assert_equal %w[找陪诊师 服务首页], config(app)["tab_bar"].pluck("label")
    save.call(form_tabs.merge("people" => { "label" => "找陪诊师", "enabled" => "0", "sort_order" => "0" }))
    assert_equal %w[服务首页], config(app)["tab_bar"].pluck("label")
  end

  test "staff tabs have fixed destinations and optional shortcuts independent of user tabs and themes" do
    app = App.create!(provider: "wechat", appid: "wx-staff-main", status: "active")
    other = App.create!(provider: "wechat", appid: "wx-staff-other", status: "active")
    sign_in_as("super_admin")
    get admins_mini_program_appearance_path(app_id: app.id)
    assert_select "#staff-navigation [role=group]", count: 4
    assert_select "#staff-navigation .nav-segmented", count: 2
    assert_select "#staff-navigation input[type=hidden][value='1']", count: 2
    assert_select "input[name*='[feedback]']", count: 0
    defaults = config(app)
    assert_equal %w[work invitations appointments mine], defaults["staff_tab_bar"].pluck("key")
    input = MiniProgramPresentation.for(app).settings
    %w[tabs staff_tabs].each { |name| input[name].each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" } }
    staff = input["staff_tabs"]
    staff["invitations"].merge!("enabled" => "0", "url" => "/pages/ucenter/feedback")
    staff["appointments"].merge!("label" => "我的行程", "sort_order" => "1")
    staff["work"]["enabled"] = "0"
    save = lambda do |form|
      patch admins_app_page_presentation_path(app),
        params: { presentation: form.merge("lock_version" => app.reload.lock_version) }
    end
    save.call(input)
    assert_response :unprocessable_content
    assert_select "#staff-navigation.active"
    assert_select "[role=alert]", /工作台/
    assert_equal defaults["staff_tab_bar"], config(app)["staff_tab_bar"]

    staff["work"]["enabled"] = "1"
    save.call(input)
    assert_response :see_other
    assert_equal %w[work appointments mine], config(app)["staff_tab_bar"].pluck("key")
    assert_equal({ "label" => "我的行程", "key" => "appointments" }, config(app)["staff_tab_bar"].second)
    staff["appointments"]["enabled"] = "0"
    save.call(input)
    assert_response :see_other
    save.call(input.except("staff_tabs").merge("appearance" => "C"))
    assert_response :see_other
    assert_equal "C", config(app)["appearance"]
    assert_equal %w[work mine], config(app)["staff_tab_bar"].pluck("key")
    assert_equal defaults["tab_bar"], config(app)["tab_bar"]
    assert_equal defaults["staff_tab_bar"], config(other)["staff_tab_bar"]
  end

  test "a legacy feedback-only bar falls back without remapping the old label or removing profile feedback" do
    rows = %w[home profile feedback].index_with { |key| { "label" => key, "sort_order" => 5, "enabled" => key == "feedback" } }
    app = App.create!(provider: "wechat", appid: "wx-legacy-feedback", status: "active", page_presentation: { "tabs" => rows })
    Link.create!(position: "profile_menu", name: "意见反馈", link_type: "page", url: "/pages/ucenter/feedback")
    assert_equal %w[home profile], config(app)["tab_bar"].pluck("icon")
    assert_equal [ "意见反馈" ], config(app).dig("links", "profile_menu").pluck("name")
    assert_equal rows, app.reload.page_presentation["tabs"]
  end

  test "the appearance sidebar opens directly with zero or one WeChat mini program" do
    sign_in_as("super_admin")
    get admins_mini_program_appearance_path
    assert_response :success
    assert_select "h2", text: "暂无微信小程序"
    assert_select "nav[aria-label=小程序]", count: 0
    assert_select "form input[name='presentation[appearance]']", count: 0
    app = App.create!(provider: "wechat", appid: "wx-appearance-only", nickname: "唯一小程序", status: "active")
    get admins_mini_program_appearance_path
    assert_response :success
    assert_select "nav[aria-label=小程序] a", count: 1
    assert_select "nav[aria-label=小程序] a.active[aria-current=page][href=?]", admins_mini_program_appearance_path(app_id: app.id), text: app.display_name
    assert_select ".card-header", text: app.display_name, count: 0
    assert_select "form[action=?]", admins_app_page_presentation_path(app)
  end

  test "legacy second-form inputs stay protected, app scoped and preserved across appearances" do
    app = App.create!(provider: "wechat", appid: "wx-second", status: "active")
    other = App.create!(provider: "wechat", appid: "wx-second-other", status: "active")
    root = Category.create!(kind: "service", name: "门诊")
    child = Category.create!(kind: "service", parent: root, name: "下级")
    project = Service.create!(category: child, name: "项目甲", enabled: true, price: 10000, duration: 240,
      rules: { requires_presence: true, no_skill_required: true })
    path = admins_app_page_presentation_path(app)
    form = MiniProgramPresentation.for(app).settings.except("staff_tabs")
    form["tabs"].each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" }
    banner = { enabled: "1", service_id: project.id, line_one: "从取号到就诊取药，", line_two: "小艾陪您一路走！" }
    choices = { "half_day_service_id" => project.id, "agency" => root.id, "care" => root.id }
    save = lambda do |**changes|
      patch path, params: { presentation: form.merge("lock_version" => app.reload.lock_version).merge(changes.stringify_keys) }
    end
    sign_in_as("operator")
    save.call(second_banner: banner)
    assert_response :forbidden
    assert_empty app.reload.page_presentation
    delete destroy_admin_session_path
    sign_in_as("super_admin")
    get admins_mini_program_appearance_path(app_id: app.id)
    assert_select "#shortcut-half_day_service_id option[selected][value=off]"
    assert_select "[id^='second-']", count: 0
    assert_select "#shortcut-care option[value=?]", child.id.to_s, count: 0
    [ { enabled: nil }, { service_id: "1x" }, { line_one: " 1" }, { line_two: "一" * 10 } ].each do |change|
      save.call(second_banner: banner.merge(change), second_shortcuts: choices)
      assert_response :unprocessable_content
      assert_select "[role=alert]"
      assert_select "#shortcut-agency option[selected][value=?]", root.id.to_s
      assert_empty app.reload.page_presentation
    end
    initial = app.lock_version
    save.call(appearance: "B", service_banner: banner.merge(button: "查看"), service_shortcuts: { care: root.id },
      second_banner: banner.merge(button: "私有"), second_shortcuts: choices.merge("family" => root.id))
    assert_response :see_other
    saved = app.reload.page_presentation
    assert_equal choices, saved["second_shortcuts"]
    assert_equal banner.stringify_keys.merge("enabled" => true), saved["second_banner"]
    assert_empty other.reload.page_presentation
    assert_empty config(app).slice("second_shortcuts", "second_banner")
    assert_equal 1, Log.where(action: "app.page_presentation", target_type: "App", target_id: app.id).count
    assert_no_changes -> { app.reload.lock_version } do
      save.call(appearance: "B", second_shortcuts: choices, second_banner: banner)
      assert_response :see_other
      save.call(second_shortcuts: { agency: child.id, half_day_service_id: -1 })
      assert_response :unprocessable_content
      assert_select "[role=alert]", /启用中的服务一级分类/
      assert_select "[role=alert]", /半天陪诊/
      save.call(lock_version: initial, second_shortcuts: { agency: "off" })
      assert_match(/已变更/, flash[:alert])
    end
    %w[A C B].each do |theme|
      save.call(appearance: theme)
      assert_response :see_other
      assert_equal saved.except("appearance"), app.reload.page_presentation.except("appearance")
    end
    save.call(appearance: "B", second_banner: { enabled: "0" }, second_shortcuts: { agency: "off" })
    assert_response :see_other
    assert_equal saved["second_banner"].merge("enabled" => false), app.reload.page_presentation["second_banner"]
    assert_equal choices.except("agency"), app.page_presentation["second_shortcuts"]
    project.update!(enabled: false)
    get admins_mini_program_appearance_path(app_id: app.id)
    assert_select "#promo-service", count: 0
    assert_select "#shortcut-half_day_service_id option[selected]", /原项目不可售/
    save.call(appearance: "B", second_shortcuts: { half_day_service_id: "off", care: "off" })
    assert_response :see_other
    refute app.reload.page_presentation.key?("second_shortcuts")
    save.call(second_shortcuts: { half_day_service_id: project.id }, second_banner: banner)
    assert_response :unprocessable_content
    assert_select "[role=alert]", /半天陪诊/
    assert_select "[role=alert]", /横幅/
    assert_equal saved["service_banner"], app.reload.page_presentation["service_banner"]
    assert_equal saved["service_shortcuts"], app.page_presentation["service_shortcuts"]
  end

  test "shortcut slots are selected per application, preserve omitted slots and clear only when requested" do
    app = App.create!(provider: "wechat", appid: "wx-shortcuts", status: "active")
    other = App.create!(provider: "wechat", appid: "wx-other-shortcuts", status: "active")
    roots = %w[甲 乙 丙].map { |name| Category.create!(kind: "service", name: name) }
    nested = Category.create!(kind: "service", parent: roots.first, name: "下级")
    plan = Category.create!(kind: "plan", name: "方案")
    inactive = Category.create!(kind: "service", name: "停用", state: "disabled")
    archived = Category.create!(kind: "service", name: "归档", state: "archived")
    path = admins_app_page_presentation_path(app)
    form = MiniProgramPresentation.for(app).settings.except("staff_tabs")
    form["tabs"].each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" }
    mapping = { "agency" => roots.last.id, "care" => roots.second.id, "family" => roots.first.id }
    save = lambda do |**changes|
      patch path, params: { presentation: form.merge("lock_version" => app.reload.lock_version).merge(changes.stringify_keys) }
    end
    sign_in_as("operator")
    save.call(service_shortcuts: mapping)
    assert_response :forbidden
    assert_empty app.reload.page_presentation
    delete destroy_admin_session_path
    sign_in_as("super_admin")
    get admins_mini_program_appearance_path(app_id: app.id)
    assert_select "script[src*='enhanced_select']", count: 1
    assert_select "select[id^='shortcut-'][data-enhanced-select='single']", count: 3
    assert_select "#shortcut-care option[value=off][selected]"
    [ nested.id, plan.id, inactive.id, archived.id ].each do |id|
      assert_select "#shortcut-care option[value=?]", id.to_s, count: 0
    end
    [ nested.id, plan.id, inactive.id, archived.id, "1x", "0", 2**63 ].each do |id|
      save.call(service_shortcuts: mapping.merge("care" => id))
      assert_response :unprocessable_content
      assert_select "[role=alert]", /启用中的服务一级分类/
      assert_empty app.reload.page_presentation
    end
    first_version = app.lock_version
    save.call(service_shortcuts: mapping)
    assert_response :see_other
    assert_equal mapping, app.reload.page_presentation.fetch("service_shortcuts")
    assert_empty other.reload.page_presentation
    refute config(app).key?("service_shortcuts")
    save.call(service_shortcuts: { care: nested.id, family: "off" })
    assert_response :unprocessable_content
    assert_equal mapping, app.reload.page_presentation.fetch("service_shortcuts")
    assert_select "#shortcut-agency option[selected][value=?]", roots.last.id.to_s
    assert_no_changes -> { app.reload.lock_version } do
      save.call(service_shortcuts: mapping)
      assert_response :see_other
      save.call(lock_version: first_version, service_shortcuts: { care: "off" })
      assert_match(/已变更/, flash[:alert])
    end
    assert_equal 1, Log.where(action: "app.page_presentation", target_type: "App", target_id: app.id).count
    %w[B C A].each do |theme|
      save.call(appearance: theme)
      assert_response :see_other
      assert_equal mapping, app.reload.page_presentation.fetch("service_shortcuts")
    end
    roots.second.update_column(:state, "disabled")
    get admins_mini_program_appearance_path(app_id: app.id)
    assert_select "#shortcut-care option[selected]", /原分类不可用/
    save.call(service_shortcuts: mapping.merge("family" => "off"))
    assert_response :see_other
    assert_equal mapping.except("family"), app.reload.page_presentation.fetch("service_shortcuts")
    save.call(service_shortcuts: { care: "off", agency: "", family: "off" })
    assert_response :see_other
    refute app.reload.page_presentation.key?("service_shortcuts")
    assert_equal %w[home profile], config(app)["tab_bar"].pluck("icon")
  end

  test "a service banner is opt in, app scoped, versioned and independent of shared links and legacy forms" do
    app = App.create!(provider: "wechat", appid: "wx-banner-one", status: "active")
    other = App.create!(provider: "wechat", appid: "wx-banner-two", status: "active")
    service = Service.create!(category: Category.create!(kind: "service", name: "门诊"),
      name: "隔离项目", enabled: true, price: 10000, duration: 60, rules: { requires_presence: true, no_skill_required: true })
    path = admins_app_page_presentation_path(app)
    form = MiniProgramPresentation.for(app).settings.except("staff_tabs")
    form["tabs"].each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" }
    banner = { enabled: "1", service_id: service.id, line_one: "隔离标题", line_two: "第二行", button: "查看项目" }
    save = ->(**changes) { patch path, params: { presentation: form.merge("lock_version" => app.reload.lock_version).merge(changes.stringify_keys) } }

    sign_in_as("operator")
    save.call(service_banner: banner)
    assert_response :forbidden
    assert_empty app.reload.page_presentation
    delete destroy_admin_session_path
    sign_in_as("super_admin")
    link = create_banner("共享图片")
    get admins_mini_program_appearance_path(app_id: app.id)
    assert_select "select#promo-service", count: 0
    assert_select "[name^='presentation[home_promo]']", count: 0
    [ { service_id: "1x" }, { service_id: nil }, { line_one: " " }, { line_one: " 首行" }, { line_two: "换\n行" },
      { button: "字" * 13 }, { enabled: "true" } ].each do |change|
      save.call(service_banner: banner.merge(change))
      assert_response :unprocessable_content
      assert_select ".invalid-feedback, [role=alert]", minimum: 1
      assert_empty app.reload.page_presentation
    end
    initial = app.lock_version
    save.call(service_banner: banner, service_shortcuts: { care: service.category_id })
    assert_response :see_other
    expected = banner.stringify_keys.merge("enabled" => true)
    assert_equal expected, app.reload.page_presentation.fetch("service_banner")
    assert_equal service.category_id, app.page_presentation.dig("service_shortcuts", "care")
    assert_empty other.reload.page_presentation
    assert_equal [ link.id ], ids(config(app), "home_banner")
    refute_includes response.body, "隔离标题"
    refute_includes config(other).to_s, "隔离标题"
    log = Log.find_by!(action: "app.page_presentation", target_type: "App", target_id: app.id)
    refute_includes log.attributes.to_s, "隔离标题"
    assert_no_changes -> { app.reload.lock_version } do
      save.call(service_banner: banner)
      assert_response :see_other
      save.call(lock_version: initial, service_banner: { enabled: "0" })
      assert_match(/已变更/, flash[:alert])
    end
    form["tabs"]["profile"]["label"] = "个人中心"
    %w[B C A].each do |appearance|
      save.call(appearance: appearance)
      assert_response :see_other
      assert_equal expected, app.reload.page_presentation.fetch("service_banner")
      assert_equal "个人中心", app.page_presentation.dig("tabs", "profile", "label")
      assert_equal appearance, app.page_presentation["appearance"]
    end
    save.call(service_shortcuts: { care: "off" })
    assert_response :see_other
    assert_equal expected, app.reload.page_presentation.fetch("service_banner")
    service.update!(enabled: false)
    save.call(service_banner: { enabled: "0" })
    assert_response :see_other
    assert_equal expected.merge("enabled" => false), app.reload.page_presentation.fetch("service_banner")
    save.call(service_banner: banner)
    assert_response :unprocessable_content
    refute app.reload.page_presentation.dig("service_banner", "enabled")
    assert_equal [ link.id ], ids(config(app), "home_banner")
  end

  test "the common home configuration is set once, validated and kept across A, B and C" do
    app = App.create!(provider: "wechat", appid: "wx-common-home", status: "active")
    other = App.create!(provider: "wechat", appid: "wx-common-other", status: "active")
    area = Area.create!(src: "fixture", src_id: 1, name: "杭州市", fullname: "杭州市", enabled: true)
    Setting.create!(key: "booking", settings: { max_days: 7 })
    root = Category.create!(kind: "service", name: "门诊")
    child = Category.create!(kind: "service", parent: root, name: "下级")
    project = Service.create!(category: child, name: "项目甲", enabled: true, price: 10000, duration: 240,
      rules: { requires_presence: true, no_skill_required: true })
    promo = { "enabled" => "1", "service_id" => project.id.to_s, "line_one" => "字" * 11, "line_two" => "第二行",
      "button" => "钮" * 12 }
    choices = { "half_day_service_id" => project.id, "agency" => root.id, "care" => root.id, "family" => root.id }
    form = MiniProgramPresentation.for(app).settings.except("staff_tabs")
    form["tabs"].each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" }
    path = admins_app_page_presentation_path(app)
    save = lambda do |**changes|
      patch path, params: { presentation: form.merge("lock_version" => app.reload.lock_version).merge(changes.stringify_keys) }
    end
    sign_in_as("operator")
    save.call(home_promo: promo, home_shortcuts: choices)
    assert_response :forbidden
    assert_empty app.reload.page_presentation
    delete destroy_admin_session_path
    sign_in_as("super_admin")

    get admins_mini_program_appearance_path(app_id: app.id)
    assert_select "form[data-mini-program-presentation-form] section.card", count: 2
    assert_select "[id^='promo-'], section[aria-label=服务推广]", count: 0
    assert_select "select[id^='shortcut-']", count: 4
    assert_select "[name^='presentation[service_'], [name^='presentation[second_']", count: 0
    assert_no_changes -> { app.reload.lock_version } do
      save.call(home_promo: { enabled: "0", service_id: "", line_one: "", line_two: "", button: "" },
        home_shortcuts: choices.transform_values { "off" })
      assert_response :see_other
    end
    assert_empty app.reload.page_presentation.slice("home_promo", "home_shortcuts")

    { line_one: "字" * 12, line_two: "字" * 12, button: "钮" * 13 }.each do |key, text|
      save.call(home_promo: promo.merge(key.to_s => text), home_shortcuts: choices)
      assert_response :unprocessable_content
      assert_select "[role=alert]", /不能换行或在首尾留空/
      assert_empty app.reload.page_presentation
    end
    save.call(home_promo: promo.merge("service_id" => "1x"),
      home_shortcuts: choices.merge("half_day_service_id" => -1, "family" => child.id))
    assert_response :unprocessable_content
    assert_select "[role=alert]", /可售服务项目/
    assert_select "#shortcut-half_day_service_id-error"
    assert_select "#shortcut-family-error"
    assert_empty app.reload.page_presentation

    initial = app.lock_version
    save.call(home_promo: promo, home_shortcuts: choices)
    assert_response :see_other
    saved = app.reload.page_presentation
    assert_equal promo.merge("enabled" => true, "service_id" => project.id), saved["home_promo"]
    assert_equal choices, saved["home_shortcuts"]
    assert_empty saved.slice("service_banner", "service_shortcuts", "second_banner", "second_shortcuts")
    assert_empty other.reload.page_presentation
    assert_no_changes -> { app.reload.page_presentation } do
      save.call(lock_version: initial, home_shortcuts: { agency: "off" })
      assert_match(/已变更/, flash[:alert])
    end

    %w[A B C].each do |appearance|
      save.call(appearance: appearance)
      assert_response :see_other
      assert_equal saved.except("appearance"), app.reload.page_presentation.except("appearance")
      get api_mini_program_services_path(app.appid), params: { area_id: area.id }
      assert_response :ok
      assert_equal choices, response.parsed_body["home_shortcuts"]
      assert_empty response.parsed_body.slice("home_promo", "service_banner", "second_banner")
    end

    save.call(home_promo: { enabled: "0" }, home_shortcuts: choices.transform_values { "off" })
    assert_response :see_other
    assert_equal saved["home_promo"].merge("enabled" => false), app.reload.page_presentation["home_promo"]
    assert_equal({}, app.page_presentation["home_shortcuts"])
    assert_equal 4, Log.where(action: "app.page_presentation", target_type: "App", target_id: app.id).count
  end

  test "conflicting legacy bindings follow the previous appearance and remain available for recovery" do
    sign_in_as("super_admin")
    roots = %w[甲 乙].map { |name| Category.create!(kind: "service", name: name) }
    first, second = %w[项目甲 项目乙].map do |name|
      Service.create!(category: roots.first, name: name, enabled: true, price: 10000, duration: 240,
        rules: { requires_presence: true, no_skill_required: true })
    end
    legacy = {
      "service_banner" => { "enabled" => true, "service_id" => first.id, "line_one" => "甲一", "line_two" => "甲二", "button" => "甲按钮" },
      "service_shortcuts" => { "agency" => roots.first.id, "care" => roots.first.id, "family" => roots.second.id },
      "second_banner" => { "enabled" => true, "service_id" => second.id, "line_one" => "乙一", "line_two" => "乙二" },
      "second_shortcuts" => { "half_day_service_id" => second.id, "care" => roots.second.id }
    }
    # agency was left hidden in B, while family is only offered by A.
    shortcuts = { "half_day_service_id" => second.id, "care" => roots.second.id, "family" => roots.second.id }
    promo = { "enabled" => true, "service_id" => second.id, "line_one" => "乙一", "line_two" => "乙二", "button" => "查看详情" }

    %w[full tabs_only].each do |kind|
      app = App.create!(provider: "wechat", appid: "wx-conflict-#{kind}", status: "active",
        page_presentation: legacy.merge("appearance" => "B"))
      assert_no_changes -> { app.reload.attributes.slice("page_presentation", "lock_version") } do
        get admins_mini_program_appearance_path(app_id: app.id)
        assert_select "[name^='presentation[home_promo]']", count: 0
        refute_includes response.body, "乙一"
        assert_select "#shortcut-agency option[selected][value=off]"
        assert_select "#shortcut-care option[selected][value=?]", roots.second.id.to_s
      end
      current = MiniProgramPresentation.for(app)
      input = current.settings.slice("tabs")
      input["tabs"].each_value { |row| row["enabled"] = row["enabled"] ? "1" : "0" }
      if kind == "full"
        input["home_shortcuts"] = MiniProgramPresentation::HOME_SHORTCUTS.keys.index_with { |key| current.home_shortcuts.fetch(key, "off") }
      end
      %w[A C B].each do |appearance|
        patch admins_app_page_presentation_path(app),
          params: { presentation: input.merge("appearance" => appearance, "lock_version" => app.reload.lock_version) }
        assert_response :see_other
        stored = app.reload.page_presentation
        assert_equal appearance, stored["appearance"]
        assert_equal promo, stored["home_promo"]
        assert_equal shortcuts, stored["home_shortcuts"]
        assert_equal legacy, stored.slice(*legacy.keys)
      end
    end
  end

  test "legacy migration keeps disabled choices and otherwise uses available bindings" do
    disabled = { "enabled" => false, "service_id" => 1, "line_one" => "甲一", "line_two" => "甲二", "button" => "查看" }
    enabled = { "enabled" => true, "service_id" => 2, "line_one" => "乙一", "line_two" => "乙二" }
    read = ->(config) { MiniProgramPresentation.for(App.new(page_presentation: config)) }
    both = { "service_banner" => disabled, "second_banner" => enabled,
      "service_shortcuts" => { "care" => 3 }, "second_shortcuts" => { "agency" => 4, "care" => 5 } }
    a = read.call(both.merge("appearance" => "A"))
    assert_equal [ false, 1 ], a.home_promo.values_at("enabled", "service_id")
    assert_equal({ "care" => 3 }, a.home_shortcuts)
    c = read.call(both.merge("appearance" => "C"))
    assert_equal [ true, 2, "查看详情" ], c.home_promo.values_at("enabled", "service_id", "button")
    assert_equal({ "care" => 3, "agency" => 4 }, c.home_shortcuts)
    only_a = read.call("appearance" => "B", "service_banner" => disabled, "service_shortcuts" => { "family" => 6 })
    assert_equal disabled, only_a.home_promo
    assert_equal({ "family" => 6 }, only_a.home_shortcuts)
    saved_off = read.call(both.merge("home_promo" => {}, "home_shortcuts" => {}))
    assert_empty saved_off.home_promo
    assert_empty saved_off.home_shortcuts
    assert_empty read.call({}).settings.slice("home_promo", "home_shortcuts")
  end

  test "service and order tabs are optional, app scoped and preserved across older forms" do
    app = App.create!(provider: "wechat", appid: "wx-more-tabs", status: "active")
    other = App.create!(provider: "wechat", appid: "wx-fewer-tabs", status: "active")
    sign_in_as("super_admin")
    tabs = MiniProgramPresentation.for(app).settings["tabs"]
    tabs.each_value { |row| row["enabled"] = "1" }
    save = lambda do |rows|
      patch admins_app_page_presentation_path(app),
        params: { presentation: { appearance: "A", lock_version: app.reload.lock_version, tabs: rows } }
      assert_response :see_other
    end
    save.call(tabs)
    result = config(app)["tab_bar"]
    assert_equal %w[home service order people profile], result.pluck("icon")
    assert_equal({ "label" => "服务", "url" => "/pages/service/index", "link_type" => "page", "icon" => "service" }, result[1])
    assert_equal({ "label" => "订单", "url" => "/pages/orders/index", "link_type" => "page", "icon" => "order" }, result[2])
    save.call(tabs.slice("home", "profile"))
    assert_equal result, config(app)["tab_bar"]
    assert_equal %w[home profile], config(other)["tab_bar"].pluck("icon")
  end

  test "only super admins may save presentation and only for a WeChat mini program" do
    app = App.create!(provider: "wechat", appid: "wx-test-scope", status: "active")
    sign_in_as("operator")
    get admins_mini_program_appearance_path
    assert_response :forbidden
    patch admins_app_page_presentation_path(app)
    assert_response :forbidden
    delete destroy_admin_session_path
    sign_in_as("super_admin")
    douyin = App.create!(provider: "douyin", appid: "tt-test-scope", status: "active")
    official = App.create!(provider: "wechat", app_type: "official_account", appid: "wx-oa-scope")
    [ douyin, official ].each do |other|
      get admins_mini_program_appearance_path(app_id: other.id)
      assert_response :not_found
      patch admins_app_page_presentation_path(other)
      assert_response :not_found
    end
    refute config(douyin).key?("appearance")
    input = MiniProgramPresentation.for(app).settings.merge("lock_version" => app.lock_version)
    input["tabs"].delete("starter")
    patch admins_app_page_presentation_path(app), params: { presentation: input.merge("appearance" => "unknown") }
    assert_response :unprocessable_content
    assert_select "[role=alert]", /有效的外观/
    assert_equal({}, app.reload.page_presentation)
  end

  test "page configuration reads and writes require a super administrator" do
    link = Link.create!(position: "profile_menu", name: "通用菜单")
    %w[operator customer_service].each do |role|
      sign_in_as(role)
      follow_redirect!
      assert_select "#sidebar-menu a", text: "小程序页面配置", count: 0
      assert_select "#sidebar-menu a", text: "小程序设置", count: 0

      [ admins_page_links_path, new_admins_page_link_path, edit_admins_page_link_path(link), image_admins_page_link_path(link) ].each do |path|
        get path
        assert_response :forbidden
      end
      assert_no_changes -> { [ Link.count, link.reload.attributes ] } do
        post admins_page_links_path(position: "profile_menu"), params: { link: { name: "无权创建" } }
        assert_response :forbidden
        patch admins_page_link_path(link), params: { link: { name: "无权编辑" } }
        assert_response :forbidden
        patch status_admins_page_link_path(link), params: { status: "disabled" }
        assert_response :forbidden
        delete admins_page_link_path(link)
        assert_response :forbidden
      end
      delete destroy_admin_session_path
    end
  end

  test "destination validation keeps page and tab routes distinct and accepts the implemented platform actions" do
    sign_in_as("super_admin")
    %w[page tab webview miniprogram].zip([
      { url: "/pages/index/index" }, { url: "/pages/ucenter/feedback" },
      { url: "http://example.com" }, { url: "pages/index/index" }
    ]).each do |type, destination|
      assert_no_difference "Link.count" do
        post admins_page_links_path(position: "profile_menu"), params: { link: { name: type, link_type: type, **destination } }
        assert_response :unprocessable_content
      end
    end

    {
      "none" => {}, "contact" => {}, "page" => { url: "/pages/ucenter/feedback" }, "tab" => { url: "/pages/index/index" },
      "webview" => { url: "https://example.com/guide" },
      "miniprogram" => { url: "pages/index/index", target_appid: "wx-target-app", page_query: "from=profile_menu&sort=recent" }
    }.each do |type, destination|
      post admins_page_links_path(position: "profile_menu"), params: { link: { name: type, link_type: type, **destination } }
      assert_response :see_other
    end
    assert_equal({ "target_appid" => "wx-target-app", "query" => { "from" => "profile_menu", "sort" => "recent" } }, Link.find_by!(link_type: "miniprogram").params)

    post admins_page_links_path, params: { link: { name: "无图轮播", link_type: "none" } }
    assert_response :unprocessable_content
    assert_select "#image-error", text: "请上传轮播图"
  end

  test "saved built-in actions keep their type while normal edits still work" do
    sign_in_as("super_admin")
    phone = Link.create!(position: "profile_menu", name: "绑定手机号", link_type: "bind_phone", sort_order: 1)
    Link.create!(position: "profile_menu", name: "账号设置", link_type: "settings")
    image = fixture_file_upload("storage.png", "image/png")
    post admins_page_links_path(position: "profile_menu"),
      params: { link: { name: "常见问题", link_type: "webview", url: "https://example.com/faq", sort_order: 2, image: } }
    assert_response :see_other
    ordinary = Link.find_by!(name: "常见问题")

    assert_no_changes -> { [ ordinary.reload.attributes, ordinary.image.blob.id ] } do
      %w[settings logout].each do |type|
        patch admins_page_link_path(ordinary), params: { link: { link_type: type, sort_order: 3 } }
        assert_response :unprocessable_content
        assert_select "input[name='link[name]'][value=?]", "常见问题"
        assert_select "input[name='link[url]'][value=?]", "https://example.com/faq"
      end
    end
    assert_no_changes -> { phone.reload.attributes } do
      %w[none settings logout].each do |type|
        patch admins_page_link_path(phone), params: { link: { name: "改名", link_type: type, sort_order: 3 } }
        assert_response :unprocessable_content
      end
      refute phone.update(link_type: "none", name: "改名")
    end

    get new_admins_page_link_path(position: "profile_menu")
    %w[bind_phone settings logout].each do |type|
      assert_select "select[name='link[link_type]'] option[value=?]", type, count: 1
    end
    get edit_admins_page_link_path(phone)
    assert_select "select[name='link[link_type]'] option", count: 1
    get edit_admins_page_link_path(ordinary)
    assert_select "select[name='link[link_type]'] option[value=none]", count: 1
    assert_select "select[name='link[link_type]'] option[value=settings]", count: 0

    patch admins_page_link_path(phone), params: { link: { link_type: "bind_phone", sort_order: 7 } }
    assert_response :see_other
    assert_equal 7, phone.reload.sort_order
    patch admins_page_link_path(ordinary), params: { link: { name: "帮助", link_type: "none", sort_order: 4 } }
    assert_response :see_other
    assert_equal [ "帮助", "none", 4 ], ordinary.reload.values_at(:name, :link_type, :sort_order)
    assert ordinary.image.attached?
  end

  private

  def sign_in_as(role)
    admin = create_authorized_admin!(username: role, role:)
    post admin_session_path, params: { admin: { username: admin.username, password: "123456" } }
    assert_redirected_to admins_root_path
  end

  def create_banner(name, app: nil)
    image = fixture_file_upload("storage.png", "image/png")
    post admins_page_links_path(app_id: app&.id, position: "home_banner"), params: { link: { name:, link_type: "none", image: } }
    assert_response :see_other
    Link.find_by!(name:)
  end

  def config(app)
    get api_app_configuration_path(app.provider, app.appid)
    assert_response :ok
    assert_equal "no-store", response.headers["Cache-Control"]
    json_response
  end

  def ids(configuration, position) = configuration.dig("links", position).pluck("id")
  def json_response = response.parsed_body
end
