require "test_helper"

class AdminNavigationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  BUSINESS = %w[预约订单 用户列表 服务人员 业务设置].freeze
  CATALOG = %w[服务项目 分类管理 技能资质 医院管理 地区管理].freeze
  FINANCE = %w[收款记录 退款记录 佣金明细 提现记录 财务设置].freeze

  test "super admin sees seven groups and the unchanged shortcuts" do
    sign_in_role("super_admin")
    get admins_root_path

    menu = sidebar
    assert_equal %w[业务管理 服务目录 财务管理 营销管理 应用管理 运营管理 系统管理], menu.keys
    assert_equal BUSINESS, menu.fetch("业务管理")
    assert_equal CATALOG, menu.fetch("服务目录")
    assert_equal FINANCE, menu.fetch("财务管理")
    assert_equal 9, menu.fetch("营销管理").size
    assert_equal %w[应用列表 公众号菜单 公众号回复 小程序设置 用户共享], menu.fetch("应用管理")
    assert_equal %w[渠道二维码 通用海报 通知记录 群通知模板], menu.fetch("运营管理")
    assert_equal %w[后台账号 后台任务 操作日志 系统记录 系统设置], menu.fetch("系统管理")
    assert_equal %w[首页 预约订单 用户列表 收款记录 应用列表 通知记录], shortcuts
  end

  test "operations sees four groups, a direct log link and settings with editable tabs" do
    sign_in_role("operator")
    get admins_root_path

    menu = sidebar
    assert_equal %w[业务管理 服务目录 财务管理 营销管理], menu.keys
    assert_equal BUSINESS, menu.fetch("业务管理")
    assert_equal CATALOG, menu.fetch("服务目录")
    assert_equal FINANCE, menu.fetch("财务管理")
    assert_direct_operation_log
    assert_equal %w[首页 共享待办 预约订单 用户列表 服务人员 收款记录], shortcuts

    assert_tab_set "业务设置", "业务设置", [
      *booking_tabs, [ "订单提醒", admins_buyer_notices_path ],
      [ "评价设置", admins_review_settings_path ], [ "投诉设置", admins_complaint_settings_path ] ]
    assert_tab_set "财务设置", "财务设置", [
      [ "佣金设置", admins_commission_settings_path ], [ "提现设置", admins_withdrawal_settings_path ] ]
  end

  test "support sees read-only entries only and restricted addresses stay forbidden" do
    sign_in_role("customer_service")
    get admins_root_path

    menu = sidebar
    assert_equal %w[业务管理 服务目录 营销管理], menu.keys
    assert_equal %w[预约订单 用户列表 业务设置], menu.fetch("业务管理")
    assert_equal CATALOG, menu.fetch("服务目录")
    assert_equal [ admins_point_accounts_path, admins_point_flows_path, admins_membership_roster_path,
      admins_benefits_path("coupon"), admins_benefits_path("plan") ], css_select("#sidebar-menu a").map { |a| a["href"] }.grep(%r{point_|membership|marketing})
    assert_direct_operation_log
    assert_equal %w[首页 共享待办 预约订单 用户列表], shortcuts

    assert_tab_set "业务设置", "业务设置", [
      *booking_tabs, [ "订单提醒", admins_buyer_notices_path ] ]
    [ admins_review_settings_path, admins_complaint_settings_path, admins_commission_settings_path,
      admins_withdrawal_settings_path, admins_point_settings_path, admins_page_links_path,
      admins_mini_program_appearance_path, edit_admins_system_settings_organization_path ].each do |path|
      get path
      assert_response :forbidden, path
    end
  end

  test "super admin keeps order notices inside the official account binding" do
    sign_in_role("super_admin")
    assert_tab_set "业务设置", "业务设置", [
      *booking_tabs, [ "评价设置", admins_review_settings_path ],
      [ "投诉设置", admins_complaint_settings_path ] ]

    get admins_buyer_notices_path
    assert_response :success
    assert_current "业务设置"
    assert_select "nav[aria-label=业务设置]", count: 0

    get admins_buyer_notices_path(from_templates: 1)
    assert_response :success
    assert_current "应用列表"
    assert_select "nav[aria-label=业务设置]", count: 0
  end

  test "related pages highlight exactly one sidebar entry" do
    sign_in_role("super_admin")
    { admins_leaves_path => "服务人员",
      admins_template_messages_path => "应用列表", admins_wechat_notifications_path => "通知记录",
      new_admins_page_link_path => "小程序设置", edit_admins_system_settings_path => "系统设置",
      new_admins_administrator_path => "后台账号" }.each do |path, entry|
      get path
      assert_response :success, path
      assert_current entry
    end

    # Old directory history addresses redirect to the shared log.
    get admins_directory_history_path("default_area_id")
    follow_redirect!
    assert_current "操作日志"
  end

  test "a single permitted finance setting opens directly without tabs" do
    source = Catalog.source
    Catalog.source = source.clone # Commission defaults only belong to the built-in catalog.
    sign_in_role("operator")
    get admins_withdrawal_settings_path

    assert_response :success
    assert_select "#sidebar-menu a[href=?]", admins_withdrawal_settings_path, text: "财务设置"
    assert_select "#sidebar-menu a[href=?]", admins_commission_settings_path, count: 0
    assert_select "nav[aria-label=财务设置]", count: 0
    get admins_commission_settings_path
    assert_response :forbidden
  ensure
    Catalog.source = source
  end

  test "shared page configuration asks for a mini program before editing its appearance" do
    first, second = %w[wx-nav-first wx-nav-second].map { |appid| App.create!(provider: "wechat", appid: appid, status: "active") }
    sign_in_role("super_admin")

    get admins_page_links_path(position: "profile_menu")
    chooser = admins_mini_program_appearance_path(choose: 1, position: "profile_menu")
    assert_select "nav[aria-label=小程序设置] a[href=?]", chooser, text: "外观设置"

    get chooser
    assert_response :success
    assert_current "小程序设置"
    assert_select "form[data-mini-program-presentation-form]", count: 0
    assert_select "nav[aria-label=小程序] a.active", count: 0
    selected = admins_mini_program_appearance_path(app_id: second.id, position: "profile_menu")
    assert_select "nav[aria-label=小程序] a[href=?]", selected
    assert_select "nav[aria-label=小程序设置] a[href=?]", admins_page_links_path(position: "profile_menu"), text: "页面配置"

    get selected
    assert_select "form[data-unsaved=false][action=?]", admins_app_page_presentation_path(second, position: "profile_menu")
    assert_select "nav[aria-label=小程序] a[href=?]", admins_mini_program_appearance_path(app_id: first.id, position: "profile_menu")
    assert_select "nav[aria-label=小程序设置] a[href=?]", admins_page_links_path(app_id: second.id, position: "profile_menu"), text: "页面配置"
  end

  test "a long app list offers an explicit unchosen entry" do
    (AdminsHelper::LIST_FILTER_LIMIT + 1).times { |i| App.create!(provider: "wechat", appid: "wx-many-#{i}", status: "active") }
    sign_in_role("super_admin")

    get admins_mini_program_appearance_path(choose: 1)

    assert_select "select[data-filter-links] option[selected][value=?]", admins_mini_program_appearance_path(choose: 1), text: "请选择小程序"
    assert_select "form[data-mini-program-presentation-form]", count: 0
  end

  test "a rejected booking value is marked for focus on its own page" do
    sign_in_role("operator")
    { "limits" => "wait_minutes", "reminders" => "material_minutes",
      "records" => "patient_limit", "conditions" => "max_days" }.each do |section, field|
      path = admins_booking_settings_path(section: section)
      get path
      tokens = css_select("input[name^='setting_token']").to_h { |input| [ input["name"][/\[(.+)\]/, 1], input["value"] ] }

      values = css_select("#booking-settings-form input[name^='booking_settings']:not([type=radio]), #booking-settings-form input[name^='booking_settings'][checked]")
        .to_h { |input| [ input["name"][/\[(.+)\]/, 1], input["value"].to_s ] }
      values["default_area_id"] = "" if section == "conditions"

      patch path, params: { booking_settings: values.merge(field => "0"), setting_token: tokens }

      assert_response :unprocessable_content, field
      assert_select "#booking-settings-form[data-unsaved=true][data-error-field=?]", "booking_settings[#{field}]"
      assert_select "#booking_settings_#{field}.is-invalid[aria-invalid=true][value='0']"
      assert_select "#booking-settings-error.invalid-feedback"
    end
  end

  private

  def booking_tabs
    [ [ "预约条件", admins_booking_settings_path ], [ "履约时限", admins_booking_settings_path(section: "limits") ],
      [ "提醒时间", admins_booking_settings_path(section: "reminders") ], [ "档案行程", admins_booking_settings_path(section: "records") ] ]
  end

  def sign_in_role(role)
    sign_in create_authorized_admin!(username: "navigation_#{role}", role: role)
  end

  def sidebar
    css_select("#sidebar-menu li.dropdown").to_h do |group|
      [ group.at_css(".dropdown-toggle").text.strip, group.css(".dropdown-item").map { |a| a.text.strip } ]
    end
  end

  def shortcuts = css_select("nav[aria-label=快捷导航] a").map { |a| a.text.strip }

  def assert_direct_operation_log
    assert_select "#sidebar-menu > ul > li.nav-item:not(.dropdown):last-child > a[href=?]", admins_operation_logs_path, text: "操作日志"
  end

  def assert_current(entry)
    assert_select "#sidebar-menu [aria-current=page]", count: 1, text: entry
  end

  # The sidebar opens the first tab; every tab keeps its own address and the same sidebar entry.
  def assert_tab_set(entry, label, tabs)
    get admins_root_path
    assert_select "#sidebar-menu a[href=?]", tabs.first.last, text: entry
    tabs.each do |name, path|
      get path
      assert_response :success, path
      assert_current entry
      assert_equal tabs, css_select("nav[aria-label='#{label}'] a").map { |a| [ a.text.strip, a["href"] ] }
      assert_select "nav[aria-label=?] a.active[aria-current=page]", label, count: 1, text: name
    end
  end
end
