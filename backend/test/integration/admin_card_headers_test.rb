require "test_helper"

# Every settings and edit card starts with one header that names its group.
class AdminCardHeadersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  BOOKING = { "conditions" => "预约范围与下单要求", "limits" => "订单各环节时限",
              "reminders" => "材料补交与预约提醒", "records" => "家庭档案与行程间隔" }.freeze

  setup do
    @writer = create_authorized_admin!(username: "headers_writer", role: "operator")
    @desk = create_authorized_admin!(username: "headers_desk", role: "customer_service")
  end

  test "booking pages share one header in edit and read-only modes" do
    { @writer => "#booking-settings-form", @desk => "#booking-settings-readonly" }.each do |actor, card|
      sign_in actor
      BOOKING.each do |section, title|
        get admins_booking_settings_path(section: section)

        assert_response :success
        assert_card_header card, title
      end
    end
  end

  test "order notices use the card header for their title and help" do
    { @writer => "#buyer-notices-form", @desk => "#buyer-notices-readonly" }.each do |actor, card|
      sign_in actor
      get admins_buyer_notices_path

      assert_response :success
      assert_card_header card, "下单人公众号提醒"
      assert_select "#{card} > .card-header button[aria-label=?]", "查看下单人公众号提醒说明"
      assert_select "#{card} .card-body h2, #{card} .card-body .card-title", count: 0
      assert_select "#buyer-notices-title", text: /适用于所有公众号.*发送提醒.*重要性/m
    end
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
    assert_card_header "section[aria-label=外观与底部导航]", "外观与底部导航"
    assert_select "section[aria-label=外观与底部导航] .card-title", count: 1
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

  def assert_card_header(card, title)
    assert_select "#{card} > .card-header", count: 1
    assert_select "#{card} > .card-header > h2.card-title", count: 1, text: title
    assert_select "#{card} > .card-header + .card-body", count: 1
  end
end
