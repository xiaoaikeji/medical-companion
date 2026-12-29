require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class OrdersFlowTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include AppointmentSetup
  include AppointmentBenefits

  setup do
    prepare_appointments
    @desk = create_authorized_admin!(username: "orderdesk", role: "customer_service")
    @operator = create_authorized_admin!(username: "orderops", role: "operator")
    @manager = create_authorized_admin!(username: "orderadmin")
    @first = record
    @second = record(@b, "second", patient_id: @same.id)
    @third = record(@c, "third", patient_id: @foreign.id)
    @waiting = record(@b, "waiting", at: @at + 3.hours, accept_coordination: true)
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
      assert_select "tbody", text: /待协调.*未支付.*待确定/m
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
      assert_select "#close-coordination form", count: 1
      assert_select "form[action*='/orders'] input[name='operation'][value='agree']", count: 0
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
      assert_equal %w[履约状态 办理进度 支付状态 应付金额 预约时间 操作], css_select("thead th").map(&:text).last(6)
      %w[履约状态 材料进度 支付状态 来源应用].each do |label|
        assert_select "nav[aria-label=?] a.active", label, text: "全部"
      end
      assert_select "td.marketing-status", count: css_select("tbody tr").size do |cells|
        cells.each { |cell| assert_equal cell.at_css(".badge").text, cell.text.strip }
      end
      assert_select 'td[data-label="办理进度"]', text: "—"
      assert_select 'td[data-label="办理进度"]', text: "待提出方案", count: 1
      assert_select 'td[data-label="材料进度"], td[data-label="协调进度"]', count: 0
      assert_select 'td[data-label="订单编号"]', text: @first.order_no
      assert_select 'td[data-label="应付金额"]', text: "188 元"
      assert_select 'td[data-label="应付金额"]', text: "待确定"
      assert_no_match(/¥|￥|\.00 元/, response.body)
    end

    [ [ 1000, "10 元" ], [ 1001, "10.01 元" ], [ 1050, "10.5 元" ] ].each_with_index do |(price, label), index|
      @service.update!(price: price)
      row = record(@a, "price-#{price}", at: @at + (index + 4).hours, accept_coordination: true, service_version: @service.lock_version)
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

  test "order filters pin active groups and reset within the current directory" do
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |scope|
      get admins_orders_path(scope)
      assert_select "button[aria-controls=order-filters][aria-expanded=false]"
      extra = %w[到场跟进 完单跟进 订单评价 投诉跟进 加时补款 变更跟进 取消跟进 支付状态 来源应用]
      assert_equal extra, css_select("#order-filters nav").map { |nav| nav["aria-label"] }
      assert_select "#order-filters nav[aria-label=订单评价]" do
        assert_select "a", count: Admins::OrderList::REVIEWS.size + 1
        Admins::OrderList::REVIEWS.each do |key, label|
          assert_select "a[href=?]", admins_orders_path(scope.merge(review: key)), text: label
        end
      end
      assert_select "#order-filters nav[aria-label=投诉跟进]" do
        assert_select "a", count: Admins::OrderList::COMPLAINTS.size + 1
        Admins::OrderList::COMPLAINTS.each do |key, label|
          assert_select "a[href=?]", admins_orders_path(scope.merge(complaint: key)), text: label
        end
      end
      assert_select "select[aria-label=加时补款]", count: 0
      assert_select "#order-filters nav.nav-pills.flex-wrap[aria-label=加时补款]" do
        assert_select "a.active[aria-current=page]", text: "全部"
        assert_select "a", count: Admins::OrderList::EXTRAS.size + 1
        Admins::OrderList::EXTRAS.each do |key, label|
          assert_select "a[href=?]", admins_orders_path(scope.merge(extra: key)), text: label
        end
      end
      assert_select "#order-filters > .list-group.border-top", count: 0
      assert_select "#order-filters nav[aria-label=履约状态], #order-filters nav[aria-label=材料进度]", count: 0
      assert_select "td.order-buyer", count: scope.empty? ? 4 : 0
      assert_select "td.order-service [data-list-text]", text: @service.name

      get admins_orders_path(scope.merge(app_id: @apps.first.id, payment_status: "unpaid"))
      assert_equal extra.excluding("来源应用", "支付状态"), css_select("#order-filters nav").map { |nav| nav["aria-label"] }
      assert_select "#order-filters nav[aria-label=来源应用], #order-filters nav[aria-label=支付状态]", count: 0
      assert_select "nav[aria-label=来源应用] a.active", text: @apps.first.nickname
      assert_select "nav[aria-label=支付状态] a.active", text: "未支付"
      assert_select ".list-search-actions a[href=?]", admins_orders_path(scope), text: /重置筛选/

      get admins_orders_path(scope.merge(complaint: "feedback"))
      assert_select "#order-filters nav[aria-label=投诉跟进]", count: 0
      assert_select "nav[aria-label=投诉跟进] a.active[aria-current=page]", text: "反馈超时"
      assert_select ".list-search-actions a[href=?]", admins_orders_path(scope), text: /重置筛选/

      get admins_orders_path(scope.merge(extra: "verify"))
      assert_select "#order-filters nav[aria-label=加时补款]", count: 0
      assert_select "nav[aria-label=加时补款] a.active[aria-current=page]", text: "退款待核账"
      assert_select ".list-search-actions a[href=?]", admins_orders_path(scope), text: /重置筛选/
    end
  end

  test "a selected searchable source remains visible and distinguishes duplicate names" do
    14.times { @apps.first.dup.tap { |app| app.update!(appid: "wx#{SecureRandom.hex(8)}") } }
    get admins_orders_path(app_id: @apps.first.id)
    assert_select "#order-filters select", count: 0
    assert_select "#order-filters select[aria-label=来源应用]", count: 0
    assert_select "select[data-enhanced-select=search][aria-label=来源应用] option[selected]", text: "榕城陪诊 · ##{@apps.first.id}"
  end

  test "card order shows the actual redemption for this buyer and order separately from payment" do
    card = pass_card
    intake = Appointments::Intake.new(@b)
    input = { key: "card", values: @values.merge(at: @at + 1.hour) }
    quote = intake.preview(**input, choice: "card", card_id: card.id, bucket: "office")
    row = intake.record!(**input, ticket: quote.ticket)
    get admins_order_path(row, owner: @buyer.id, patient: @patient.id)
    assert_response :ok
    assert_select "#order-fees > #amount.gap-3 > section.card", count: 2
    assert_select "#amount > .card:first-child > .card-header", text: "订单金额"
    assert_select "#amount > .card:last-child > .card-header", text: "结算明细"
    assert_select "#amount", text: /结算方式.*次卡抵扣.*使用次卡.*门诊关怀卡.*使用次数.*1 次/m
    assert_select "#amount .badge.bg-warning-lt", text: "待核销"
    assert_select "#amount [aria-label='查看核销状态说明'][data-bs-trigger='hover focus click'][title*='正式开始服务']"
    assert_select "#amount [aria-label='查看付款截止说明']", count: 0
    assert_no_match(/无需发起微信支付|已占用 1 次|权益用量/, response.body)
    assert_safe

    entry = card.pass_entries.sole
    { "confirmed" => "已核销", "returned" => "已退次", "closed" => "已释放" }.each do |state, label|
      entry.update!(state: state)
      get admins_order_path(row)
      assert_select "#amount .badge", text: label
    end
    row.update_column(:checkout, row.checkout.merge("card_id" => pass_card.id))
    get admins_order_path(row)
    assert_select "#amount .badge", text: "待核实"
    assert_select "#amount .badge", text: "已释放", count: 0
  end

  test "checkout facts and coordination rules stay in their own fields" do
    get admins_order_path(@first)
    assert_select "#amount", text: /单次付费.*付款截止.*付款剩余/m
    assert_select "#amount [aria-label='查看核销状态说明']", count: 0
    get admins_order_path(@waiting)
    assert_select "#coordination [aria-label='查看客服协调说明'][title*='不收款']"
    assert_select "#coordination", text: /协调原因.*原时段无人可接/m
    assert_no_match(/协调期间不收款/, css_select("#coordination").first.text)
    assert_select "#amount", text: /应付金额.*待确定/m
    assert_select "#amount > section.card", count: 1

    intake = Appointments::Intake.new(@a)
    input = { key: "covered", values: @values.merge(at: @at + 1.hour) }
    quote = intake.preview(**input, choice: "coupon", coupon_id: voucher(@service.price).id)
    row = intake.record!(**input, ticket: quote.ticket)
    get admins_order_path(row)
    assert_select "#amount", text: /优惠全额抵扣.*陪诊关怀券/m
    assert_select "#amount [aria-label='查看支付状态说明'][title*='无需现金付款']"
    assert_no_match(/核销状态|付款截止|无需发起微信支付/, css_select("#amount").first.text)

    @first.update_columns(checkout: nil, expires_at: nil)
    get admins_order_path(@first)
    assert_select "#amount", text: /计价状态.*待核价.*付款时限.*未开始/m
    assert_select "#amount [aria-label='查看计价状态说明']"
  end

  test "refund progress accompanies fulfillment without reclassifying paid or unpaid orders" do
    @first.update!(status: "cancelled", payment_status: "paid", paid_at: Time.current, paid: @first.payable, refund_status: "processing")
    get admins_orders_path(q: @first.order_no)
    assert_select "td.marketing-status .badge", text: "已取消"
    assert_select "td.marketing-status .badge", count: 1
    assert_select "td[data-label='支付状态'] .badge", text: "退款中"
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
    get admins_orders_path(owner: @buyer.id, patient: @patient.id, material: "materials", status: "accepted")
    assert_response :forbidden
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
    35.times { |n| record(@a, "p#{n}", at: @at + (n + 4).hours, accept_coordination: true) }
    filters = { status: "coordinating", app_id: @apps.first.id, date_range: Date.current.iso8601, q: "山茶", page: 2 }
    get admins_orders_path(filters)
    assert_response :ok
    link = Nokogiri::HTML(response.body).at_css("tbody a.btn-info")
    assert link
    get admins_orders_path(filters.merge(page: 999))
    assert_response :ok
    assert_select "tbody a.btn-info[href=?]", link["href"], count: 1
    assert_select ".empty", count: 0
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
    order = record(@a, "home", at: @at + 5.hours, service_version: @service.lock_version, hospital_id: nil, address: "虚构小区九号楼七室",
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

  test "coordination uses same scoped detail, signs the exact alternate time, and never accepts buyer actions" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 30))
    filters = { status: "coordinating", app_id: @apps.last.id, q: @waiting.order_no, owner: @buyer.id,
      patient: @patient.id, page: 2, back: { q: "山茶" } }
    get admins_order_path(@waiting, filters.merge(plan_date: @at.to_date.iso8601, plan_time: "11:00"))
    assert_response :ok
    assert_select "#offer-coordination .modal-title", text: "提出协调方案"
    assert_select "#coordination form .col-sm label.required", count: 2
    assert_select "#offer-coordination .modal-dialog-scrollable"
    assert_select "script[src*='enhanced_select']", count: 1
    assert_select "link[href*='tom-select.bootstrap5']", count: 1
    assert_select "#offer-coordination select[name=ticket][data-enhanced-select=search][data-inline-dropdown][required][placeholder='请选择服务人员']"
    assert_select "#coordination button[data-bs-target] svg", count: 2
    assert_select "#close-coordination form"
    assert_select "input[name=page][value='2']"
    assert_safe
    ticket = css_select("#offer-coordination select[name=ticket] option").last["value"]
    path = coordinate_admins_order_path(@waiting, filters)
    args = { operation: "propose", version: @waiting.lock_version, ticket: ticket }
    post path, params: args.merge(operation: "agree")
    assert_response :bad_request
    post path, params: args.merge(ticket: "#{ticket}x")
    assert_equal "waiting", @waiting.reload.coordination["state"]
    sign_in @operator
    post path, params: args
    assert_equal "waiting", @waiting.reload.coordination["state"]
    sign_in @desk
    post path, params: args.merge(price: 1, status: "scheduled", taker_id: 42, plan_time: "09:00")
    assert_redirected_to admins_order_path(@waiting, filters)
    follow_redirect!
    assert_select "#coordination", text: /待通知下单人/
    assert_select "#coordination", text: /下一步.*通知下单人查看方案/m
    assert_select "#coordination", text: /小林/
    assert_select "#coordination details summary", text: /协调记录（1）/
    assert_select "#coordination .timeline-event", text: /提出协调方案.*记录时间.*计划开始/m
    assert_safe
    assert_equal @taker.id, @waiting.reload.coordination["taker_id"]
    assert_equal @at + 1.hour, Time.zone.iso8601(@waiting.coordination["start_at"])
    assert_nil @waiting.amount_due
    post path, params: args
    log = Log.find_by!(action: "appointment.proposed")
    assert_equal 1, Log.where(action: log.action).count
    get admins_operation_log_path(log)
    assert_response :ok
    assert_includes response.body, @waiting.order_no
    assert_safe
    sign_in @operator
    get admins_operation_log_path(log)
    assert_response :not_found
    sign_in @manager
    get admins_operation_log_path(log)
    assert_response :ok
  end

  test "a stale operator or wrong account path cannot act even with the original version and URL" do
    version = @waiting.lock_version
    args = { operation: "unable", version: version }
    post coordinate_admins_order_path(@waiting, owner: @other.id), params: args
    assert_response :not_found
    sign_in @desk
    post coordinate_admins_order_path(@waiting, owner: @buyer.id, patient: @same.id), params: args
    assert_response :not_found
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    sign_in @desk
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.first.id ]))
    post coordinate_admins_order_path(@waiting), params: args
    assert_response :not_found
    sign_in @desk
    grant.delete
    post coordinate_admins_order_path(@waiting), params: args
    assert_response :forbidden
    assert_raises(ActiveRecord::RecordNotFound) { Appointments::Coordination.unable!(@desk, @waiting.id, version: version) }
    assert_equal "coordinating", @waiting.reload.status
  end

  private

  def assert_safe
    refute_match(/13000005555|13000008887|郑小秋|王明华|TEST-ONLY|SPECIMEN|request_digest|idempotency_key/, response.body)
  end
end
