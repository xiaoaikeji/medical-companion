require "test_helper"
require_relative "../support/appointment_setup"

class OrdersFlowTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include AppointmentSetup

  setup do
    prepare_appointments
    @desk = create_authorized_admin!(username: "orderdesk", role: "customer_service")
    @operator = create_authorized_admin!(username: "orderops", role: "operator")
    @manager = create_authorized_admin!(username: "orderadmin")
    @first = record
    @second = record(@b, "second", patient_id: @same.id)
    @third = record(@c, "third", patient_id: @foreign.id)
    @assessment = Assessment.new(:coordinate, nil, [])
    @waiting = record(@b, "waiting", accept_coordination: true)
    sign_in @desk
  end

  test "one read-only order directory across sources, roles, states and arbitrary filters" do
    [ @desk, @operator, @manager ].each do |admin|
      sign_in admin
      get admins_orders_path
      assert_response :ok
      assert_select "#sidebar-menu .dropdown-item[aria-current=page]", text: "预约订单"
      assert_select "tbody tr", count: 4
      assert_select ".point-origin[title*=?]", @apps.first.appid, text: "榕城陪诊", count: 2
      assert_select "tbody", text: /待客服协调.*未支付.*待确定/m
      assert_select ".list-keyword input[name=q],.list-date input[name=date_range]", count: 2
      assert_safe
      get admins_orders_path(q: @buyer.user_no, app_id: @apps.last.id, status: "pending_payment", payment_status: "unpaid")
      assert_select "tbody tr", count: 1, text: /#{@second.order_no}/
      get admins_orders_path(q: @first.order_no.downcase)
      assert_select "tbody tr", count: 1, text: /#{@first.order_no}/
      get admins_orders_path(q: "山茶")
      assert_select "tbody tr", count: 3
      get admins_orders_path(q: "找不到的用户")
      assert_select "h2", text: "暂无符合条件的订单"
      get admins_orders_path(date_range: "2026-02-31")
      assert_response :unprocessable_content
      assert_select "tbody tr", count: 0
      get admins_order_path(@waiting)
      assert_response :ok
      assert_match(/待确定/, response.body)
      assert_match(/未支付/, response.body)
      assert_select "form[action*='/orders']", count: 0
      assert_safe
    end
    [ :put, :patch, :delete, :post ].each do |method|
      path = method == :post ? admins_orders_path : admins_order_path(@first)
      assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path(path, method: method) }
    end
  end

  test "order columns, business numbers and amounts use shared admin conventions in every scope" do
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |scope|
      get admins_orders_path(scope)
      assert_response :ok
      assert_equal %w[履约状态 支付状态 应付金额 预约时间 操作], css_select("thead th").map(&:text).last(5)
      assert_select 'td[data-label="订单编号"]', text: @first.order_no
      assert_select 'td[data-label="应付金额"]', text: "188 元"
      assert_select 'td[data-label="应付金额"]', text: "待确定"
      assert_no_match(/¥|￥|\.00 元/, response.body)
    end

    [ [ 1000, "10 元" ], [ 1001, "10.01 元" ], [ 1050, "10.5 元" ] ].each do |price, label|
      @service.update!(price: price)
      row = record(@a, "price-#{price}", accept_coordination: true, service_version: @service.lock_version)
      get admins_order_path(row)
      assert_response :ok
      assert_includes response.body, label
      assert_includes response.body, row.order_no
      assert_select ".badge", text: "无退款"
      assert_includes response.body, "待确定"
      assert_includes response.body, "0 元"
      assert_no_match(/¥|￥|\.00 元/, response.body)
    end
  end

  test "refund progress accompanies fulfillment without reclassifying paid or unpaid orders" do
    @first.update!(status: "cancelled", payment_status: "paid", paid_at: Time.current, paid: @first.payable, refund_status: "processing")
    get admins_orders_path(q: @first.order_no)
    assert_select "td.marketing-status .badge", text: "已取消"
    assert_select "td.marketing-status .badge", text: "退款中"
    assert_select "td[data-label='支付状态'] .badge", text: "已支付"
    get admins_order_path(@first)
    assert_select ".badge", text: "退款中"
    get admins_orders_path(q: @waiting.order_no)
    assert_select "td.marketing-status .badge", count: 1
    assert_select "td[data-label='应付金额']", text: "待确定"
  end

  test "the actual originating app and buyer determine access even for bookmarked links" do
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.first.id ], "user_ids" => [ @buyer.id ]))
    get admins_orders_path
    assert_response :ok
    assert_select "tbody tr", count: 1
    assert_not_includes response.body, @apps.last.nickname
    assert_not_includes response.body, @third.order_no
    get admins_order_path(@second, app_id: @apps.first.id)
    assert_response :not_found
    get admins_orders_path(app_id: @apps.last.id)
    assert_response :not_found
    get admins_order_path(@third)
    assert_response :not_found
    get admins_user_patient_path(@buyer, @same)
    assert_response :ok
    assert_select ".page-header a[href*='/orders']", count: 0
    get admins_order_path(@first)
    assert_response :ok
    assert_not_includes response.body, "尾号 5555"
    grant.delete
    get admins_order_path(@first)
    assert_response :forbidden
    get admins_orders_path
    assert_response :forbidden
    system_only = Admin.create!(username: "sys_only", role: "super_admin")
    sign_in system_only
    get admins_orders_path
    assert_response :forbidden
    get admins_order_path(@first)
    assert_response :forbidden
  end

  test "owner and profile drilldowns preserve user, profile, service and page without crossing names" do
    back = { q: "山茶", page: "2", status: "active" }
    get admins_user_path(@buyer, back)
    assert_select "a[href*='/orders?']", text: /预约订单/
    get admins_orders_path(owner: @buyer.id, back: back)
    assert_select "tbody tr", count: 3
    assert_select "a[href=?]", admins_user_path(@buyer, back), text: /返回用户详情/
    profile = { document: "insurance", page: 3, service_id: @service.id, back: back }
    get admins_user_patient_path(@buyer, @patient, profile)
    link = Nokogiri::HTML(response.body).at_css("a[href*='/orders?']")["href"]
    get link
    assert_response :ok
    assert_select "tbody tr", count: 2
    assert_not_includes response.body, @second.order_no
    assert_select "a[href=?]", admins_user_patient_path(@buyer, @patient, profile), text: /返回家庭档案详情/
    get Nokogiri::HTML(response.body).at_css("tbody a.btn-info")["href"]
    assert_response :ok
    assert_select "a[href=?]", link, text: /返回预约订单/
    assert_safe
    get admins_order_path(@second, owner: @buyer.id, patient: @patient.id)
    assert_response :not_found
    get admins_orders_path(owner: @other.id, patient: @patient.id)
    assert_response :not_found
    get admins_order_path(@third, owner: @buyer.id)
    assert_response :not_found
    get admins_orders_path(patient: @patient.id)
    assert_response :not_found
  end

  test "page two returns to the same scope, date and keyword, archived patient still has history" do
    35.times { |n| record(@a, "p#{n}", accept_coordination: true) }
    filters = { status: "coordinating", app_id: @apps.first.id, date_range: Date.current.iso8601, q: "山茶", page: 2 }
    get admins_orders_path(filters)
    assert_response :ok
    link = Nokogiri::HTML(response.body).at_css("tbody a.btn-info")
    assert link
    get link["href"]
    assert_select "a[href=?]", admins_orders_path(filters), text: /返回预约订单/
    @second.update!(status: "cancelled", payment_status: "closed")
    @same.update!(deleted_at: Time.current)
    get admins_order_path(@second)
    assert_response :ok
    assert_match(/王＊＊/, response.body)
    get admins_orders_path(owner: @buyer.id, patient: @same.id)
    assert_response :not_found
  end

  test "home details stay private, only a permitted phone tail appears and no login profile leaks" do
    @service.update!(location_type: "home", rules: @service.rules.merge("emergency_contact_required" => true))
    order = record(@a, "home", service_version: @service.lock_version, hospital_id: nil, address: "虚构小区九号楼七室",
      emergency_contact: { name: "周小云", phone: "13000003333" }, accept_coordination: true)
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("fields" => [ "mobile" ]))
    get admins_order_path(order)
    assert_response :ok
    assert_match(/尾号 5555/, response.body)
    assert_not_includes response.body, "虚构小区"
    assert_not_includes response.body, "周小云"
    assert_not_includes response.body, "13000003333"
    assert_safe
  end

  private

  def assert_safe
    refute_match(/13000005555|13000008887|郑小秋|王明华|TEST-ONLY|SPECIMEN|request_digest|idempotency_key/, response.body)
  end
end
