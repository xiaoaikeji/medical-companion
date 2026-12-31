require "test_helper"

# Every settings and edit card starts with one header that names its group.
class AdminCardHeadersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @writer = create_authorized_admin!(username: "headers_writer", role: "operator")
    @desk = create_authorized_admin!(username: "headers_desk", role: "customer_service")
  end

  test "operators see the active tab label on each settings card and page" do
    sign_in @writer

    [ *booking_pages, admins_buyer_notices_path, admins_review_settings_path, admins_complaint_settings_path,
      *marketing_pages ].each { |path| assert_card_matches_tab path }
    # Each finance page holds several groups, which keep their own headings.
    [ admins_commission_settings_path, admins_withdrawal_settings_path ].each { |path| assert_page_matches_tab path }
  end

  test "read-only pages use the same titles" do
    sign_in @desk

    [ *booking_pages, admins_buyer_notices_path ].each { |path| assert_card_matches_tab path }
    assert_select "#buyer-notices-readonly > .card-header button[aria-label=?]", "查看订单提醒说明"
    assert_select "#buyer-notices-title", text: /适用于所有公众号.*发送提醒.*重要性/m
  end

  test "system titles follow their tabs, with help where the name needs context" do
    sign_in create_authorized_admin!(username: "headers_owner")

    help = { "机构资料" => "关于我们", "微信支付" => "普通商户直连", "地图服务" => "IP 归属地", "后台外观" => "全后台默认外观" }
    %w[organization contact wechat_pay map wecom_notifications storage appearance].each do |name|
      title = assert_card_matches_tab(public_send("edit_admins_system_settings_#{name}_path"))
      button = "#content .card > .card-header button[data-bs-toggle=tooltip][data-bs-trigger='hover focus click'][aria-label='查看#{title}说明']"
      assert_select button, count: help.key?(title) ? 1 : 0
      assert_select "#{button}[title*=?]", help[title] if help.key?(title)
    end
  end

  test "the first card heading on both mini program tabs is the tab label" do
    app = App.create!(provider: "wechat", appid: "wx-headers", nickname: "示例小程序", status: "active")
    sign_in create_authorized_admin!(username: "headers_owner")

    [ admins_page_links_path, admins_page_links_path(app_id: app.id, position: "profile_menu"),
      admins_mini_program_appearance_path, admins_mini_program_appearance_path(app_id: app.id) ].each do |path|
      title = assert_page_matches_tab(path)
      assert_equal title, css_select("#content .card h2").first.text.strip, path
    end

    get admins_page_links_path(app_id: app.id, position: "profile_menu")
    header = "section[aria-label=页面配置列表] > .card-header"
    assert_select "#{header} h2.card-title + span", text: Link::POSITIONS.fetch("profile_menu")
    assert_select "#{header} h2.card-title ~ button[aria-label=查看配置生效说明]", count: 1
    assert_select "#{header} h2.card-title ~ .badge", text: "跟随通用"
  end

  test "new and edit pages that share a form show the same header" do
    owner = create_authorized_admin!(username: "headers_owner")
    sign_in owner

    [ new_admins_administrator_path, edit_admins_administrator_path(@writer) ].each do |path|
      get path
      assert_response :success
      assert_card_header "#content form.card", "账号信息与权限"
    end
  end

  test "account and mini program appearance cards are titled" do
    App.create!(provider: "wechat", appid: "wx-headers", status: "active")
    sign_in create_authorized_admin!(username: "headers_owner")

    get edit_admins_account_path
    assert_card_header "#content form.card", "登录密码"
    assert_select "#content .card-header .card-actions", text: /headers_owner.*超级管理员/m

    get admins_mini_program_appearance_path
    assert_card_header "section[aria-label=外观设置]", "外观设置"
    assert_select "section[aria-label=外观设置] .card-title", count: 1
  end

  test "a service commission card keeps its header when stored terms need checking" do
    Setting.create!(key: "commission", settings: { "rate_bps" => "unknown" })
    sign_in create_authorized_admin!(username: "headers_owner")

    get new_admins_service_path

    assert_response :success
    assert_select "section.card > .card-header + .card-body", text: /请先核实项目和平台原有的佣金设置/
    assert_select "section.card:has(> .card-body.text-warning) > .card-header h2.card-title", text: "服务佣金"
  end

  test "a points preview follows the settings and leaves the card header first" do
    sign_in create_authorized_admin!(username: "headers_owner")
    original = Points::Settings.instance_method(:save!)
    Points::Settings.define_method(:save!) { |*, **| raise PeizhenForecast::Review.new([], nil) }

    patch admins_point_settings_path, params: { point_settings: { valid_days: "30", revision: "0" } }

    assert_response :unprocessable_content
    assert_select "#content form.card > .card-header + .card-body + [data-forecast] + .card-footer", count: 1
    assert_select "#content form.card > .card-header", count: 1
  ensure
    Points::Settings.define_method(:save!, original)
  end

  private

  def booking_pages
    [ admins_booking_settings_path, *%w[limits reminders records].map { |section| admins_booking_settings_path(section: section) } ]
  end

  def marketing_pages
    [ admins_point_settings_path, admins_membership_settings_path,
      admins_marketing_settings_path("coupon"), admins_marketing_settings_path("plan") ]
  end

  def assert_page_matches_tab(path)
    get path
    assert_response :success, path
    title = css_select("#content .nav-tabs a.active[aria-current=page]").sole.text.strip
    assert_equal title, css_select("#content .page-title").sole.text.strip, path
    title
  end

  def assert_card_matches_tab(path)
    title = assert_page_matches_tab(path)
    assert_select "#content .card > .card-header", count: 1
    assert_equal title, css_select("#content .card > .card-header > h2.card-title").sole.text.strip, path
    title
  end

  def assert_card_header(card, title)
    assert_select "#{card} > .card-header", count: 1
    assert_select "#{card} > .card-header > h2.card-title", count: 1, text: title
    assert_select "#{card} > .card-header + .card-body", count: 1
  end
end
