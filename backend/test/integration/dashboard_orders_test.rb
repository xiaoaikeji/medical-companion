require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class DashboardOrdersTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService

  setup do
    @operator = create_authorized_admin!(username: "office", role: "operator")
    @chief = create_authorized_admin!(username: "manager")
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
    sign_in @operator
  end

  test "local midnight moves appointment and creation windows independently and each link keeps its scope" do
    expired = booked(accept: false)
    unknown = covered("unknown", nil)
    later = covered("later", @at + 2.days)
    midnight = @at.beginning_of_day
    travel_to midnight - 1.second
    list "today", []
    list "plan", [ expired, unknown ]
    list "assign", [ expired ]
    list "undated", [ unknown ]
    travel_to midnight
    tomorrow = covered("next", @at.tomorrow)
    unpaid = record(@a, "new", at: @at + 3.days, service_version: @service.lock_version)
    list "today", [ expired ]
    list "today_scheduled", []
    list "today_pending_confirmation", [ expired ]
    list "alert_pending_confirmation", [ expired ]
    get admins_root_path
    assert_select "a[href=?]", admins_orders_path(from: "dashboard", focus: "alert_pending_confirmation"), text: /接单超时/
    list "assign", [ expired, tomorrow ]
    list "plan", [ expired, tomorrow, unknown ]
    list "today", [], date_range: Date.current.iso8601
    list "today", [ expired ], q: expired.order_no, page: 99
    assert_select "a[href=?]", admins_root_path, text: /返回工作台/
    path = css_select("tbody a").first["href"]
    get path
    assert_response :success
    back = css_select('a[aria-label="返回预约订单"]').first["href"]
    assert_equal({ "from" => "dashboard", "focus" => "today", "q" => expired.order_no }, Rack::Utils.parse_nested_query(URI(back).query))
    get back
    assert_response :success
    assert_select "tbody tr", count: 1
    sign_in @chief
    get admins_root_path
    chart = JSON.parse(css_select("[data-admin-chart]").sole["data-admin-chart"])
    assert_equal [ 0, 0, 0, 0, 0, 3, 2 ], chart.fetch("series").sole.fetch("data")
    get chart.fetch("links").last
    assert_orders [ tomorrow, unpaid ]
    get chart.fetch("links")[-2]
    assert_orders [ expired, unknown, later ]
    get css_week_link
    assert_orders [ expired, unknown, later, tomorrow, unpaid ]
    get admins_orders_path(focus: "anything")
    assert_response :not_found
  end

  test "two overdue timers count one case and multiple cases on one order produce just one priority row" do
    sign_in @desk
    row = booked
    travel_to @at + 20.minutes
    exception(row)
    sign_in @operator
    get admins_root_path
    assert_select "a[href=?]", admins_orders_path(from: "dashboard", focus: "alert_scheduled"), text: /签到异常/
    list "alert_scheduled", [ row ]
    sign_in @desk
    2.times do |i|
      claim(row, "same#{i}")
      travel 5.minutes
    end
    others = 3.times.map do |i|
      record(@a, "other#{i}", at: @at + (i + 5).days, service_version: @service.lock_version).tap { |r| claim(r, "other#{i}") }
    end
    first = row.reload.details.fetch("complaints").values.min_by { |item| item.fetch("respond_by") }
    travel_to Time.zone.parse(first.fetch("resolve_by")) + 1.day
    fresh = record(@a, "recent", at: @at + 15.days, service_version: @service.lock_version)
    claim(fresh, "fresh")
    get admins_root_path
    assert_response :success
    assert_select '[data-task="complaint"] strong', text: "6"
    assert_select "a[href=?]", admins_tasks_path(desk: "complaint", delay: "overdue"), text: /其中 5 件已超时/
    assert_select 'a[aria-label="查看全部优先跟进订单"]'
    assert_select 'a[href*="#complaint-"]', count: 3
    assert_select 'a[href$="#fulfillment"]', count: 1
    item = css_select('a[href*="#complaint-"]').first["href"]
    assert_equal "complaint-#{first.fetch('no')}", URI(item).fragment
    get item
    assert_response :success
    assert_select "[id=?]", URI(item).fragment
    list "visits", [ row ]
    list "missed", [ row, *others ]
    list "priority", [ row, *others ]
    get admins_tasks_path(desk: "complaint")
    assert_select "tbody tr", count: 6
    get admins_tasks_path(desk: "complaint", delay: "overdue")
    assert_select "tbody tr", count: 5
    limit_to @desk, @apps.last
    list "missed", []
    get item
    assert_response :not_found
    get admins_root_path
    assert_select 'a[href*="#complaint-"]', count: 0
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").destroy!
    get admins_orders_path(focus: "priority")
    assert_response :forbidden
    get admins_root_path
    assert_select "[data-dashboard]", count: 0
  end

  test "global customer service may verify leave while scoped customer service and operators cannot" do
    row = booked
    no = as_worker { Appointments::Leave.file!(@session, key: "leave", start_at: @at, end_at: @at + 1.hour, reason: "预约调整") }
    [ @desk, @operator ].each do |admin|
      sign_in admin
      get admins_root_path
      assert_select '[data-task="leave"] strong', text: "1"
      get admins_tasks_path(desk: "leave", q: no)
      assert_select "tbody tr", count: 1
      detail = css_select('tbody a[href*="leave-order-"]').first["href"]
      get detail
      assert_response :success
      assert_select "#leave-order-#{row.id}"
      limit_to admin, @apps.first
      get admins_root_path
      assert_select '[data-task="leave"]', count: 0
      get admins_tasks_path(desk: "leave")
      assert_response :not_found
      get detail
      assert_response :forbidden
    end
  end

  test "a canceled summary offers a retry and never presents missing data as zero" do
    cancel_summary = lambda do |*event|
      raise ActiveRecord::QueryCanceled if event.last[:sql].include?("desk_cases")
    end
    ActiveSupport::Notifications.subscribed(cancel_summary, "sql.active_record") do
      get admins_root_path
    end
    assert_select "[role=alert]", text: /暂时无法加载工作台/
    assert_select "main a[href=?]", admins_root_path, text: "重试"
    assert_select "[data-dashboard], [data-task]", count: 0
    get admins_root_path
    assert_select "[data-dashboard=operations]"
    assert_select "[data-task=booking] strong", text: "0"
  end

  test "order lookup resolves a supplement to its original and the chart counts only the original" do
    serving
    extra = reserve
    sign_in @desk
    [ extra.order_no, @row.order_no, @buyer.nickname, @buyer.user_no ].each do |term|
      get admins_orders_path(from: "dashboard", q: term)
      assert_orders [ @row ]
    end
    sign_in @chief
    get admins_root_path
    chart = JSON.parse(css_select("[data-admin-chart]").sole["data-admin-chart"])
    assert_equal [ 0, 0, 0, 0, 0, 1, 0 ], chart.fetch("series").sole.fetch("data")
    list "today", [ @row ]
    list "alert_in_service", [ @row ]
    get admins_root_path
    assert_select "a[href=?]", admins_orders_path(from: "dashboard", focus: "alert_in_service"), text: /人员迟到/
  end

  test "notification detail returns to failures and all applications is independent of the default platform" do
    sign_in @chief
    other = App.create!(provider: "douyin", appid: "other-platform", nickname: "第二平台", status: "disabled")
    failed, = %w[failed sent].map do |state|
      Notification.create!(subject: @apps.first, event: "activity_start", status: state, idempotency_key: state,
        payload: { target: { channel_type: "wecom_group" }, messages: [ { type: "text", id: "sample", content: { text: "测试通知" } } ] })
    end
    get admins_root_path
    assert_select "a[href=?] strong", admins_apps_path(provider: "all", app_type: "all"), text: "2"
    assert_select "a[href=?] strong", admins_notifications_path(view: "failed"), text: "1"
    get admins_notifications_path(view: "failed")
    assert_select "tbody tr", count: 1
    path = admins_notification_path(failed, view: "failed")
    assert_select "a[href=?]", path
    get path
    assert_select "a[href=?]", admins_notifications_path(view: "failed"), text: /返回列表/
    get admins_apps_path
    assert_select "tbody", text: /#{other.nickname}/, count: 0
    get admins_apps_path(provider: "all", app_type: "all")
    assert_select "tbody", text: /#{other.nickname}/
    get new_admins_app_path(list: { provider: "all", app_type: "all" })
    assert_response :success
    assert_select "#app_provider option[selected]", text: App::PROVIDERS.fetch("wechat")
    assert_select "#app_app_type option[selected]", text: App::TYPES.fetch("mini_program")
    assert_select "a[href=?]", admins_apps_path(provider: "all", app_type: "all"), text: /返回/
    sign_in @desk
    get path
    assert_response :forbidden
    get admins_apps_path(provider: "all", app_type: "all")
    assert_response :forbidden
  end

  private

  def limit_to(admin, app)
    grant = Setting.find_by!(key: "admin_user_access:#{admin.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ app.id ], "user_ids" => [ @buyer.id ]))
  end

  def claim(row, key)
    Appointments::Complaint.request!(@a, row.id, key: key, version: row.reload.lock_version, type: "其他", description: "请核实办理情况")
  end

  def covered(key, at)
    args = { key: key, values: @values.merge(at: at, service_version: @service.lock_version) }
    ticket = @intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
    order = @intake.record!(**args, ticket: ticket)
    @pay.cover!(order.id, ticket: ticket)
    order.reload
  end

  def list(key, expected, **options)
    get admins_orders_path(from: "dashboard", focus: key, **options)
    assert_orders expected
  end

  def assert_orders(expected)
    assert_response :success
    assert_equal expected.map(&:order_no).sort, css_select('tbody td[data-label="订单编号"]').map { |cell| cell.text.strip }.sort
  end

  def css_week_link
    get admins_root_path
    css_select("a").find { |link| link.text.include?("近 7 天合计") }["href"]
  end
end
