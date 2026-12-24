require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_worker"
require_relative "../support/appointment_benefits"
require_relative "../support/wechat_http_test"
require_relative "../support/wechat_pay_protocol"

class AppointmentPaymentsTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentWorker
  include AppointmentBenefits
  include WechatHttpTest
  include WechatPayProtocol
  include Devise::Test::IntegrationHelpers

  setup do
    install_wechat_stubs
    prepare_appointments
    @mini_program = @apps.first
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @identity.update!(last_sign_in_at: Time.current)
    @pay = Appointments::Payment.new(@a)
    @intake = Appointments::Intake.new(@a)
    @transaction = "420000000000000000001"
  end

  teardown { remove_wechat_stubs }

  %w[v2 v3].each do |version|
    test "#{version} stores the original verified request, reuses it and applies a late signed notification exactly once" do
      grant_points(1500)
      coupon = voucher
      order = submit(choice: "coupon", coupon_id: coupon.id, use_points: true)
      start(order, version)
      @settings.update!(settings: @settings.settings.merge("payment_minutes" => 100))
      @service.update!(price: 25000)
      retrying = @pay.checkout!(order.id, client_ip: "127.0.0.2")
      assert_equal order.expires_at, retrying[:expires_at]
      assert_equal order.payment_no, retrying[:payment_no]
      assert_equal 1, @attempts
      assert_equal 15300, order.payable
      assert_equal "held", coupon.reload.state
      assert_raises(Patients::Denied) { Appointments::Payment.new(@b).checkout!(order.id) }
      assert_raises(Patients::Denied) { Appointments::Payment.new(@c).query!(order.id) }
      assert_raises(ActiveRecord::RecordInvalid) { order.update!(payment: order.payment.merge("mch_id" => "1")) }
      order.reload
      paid = order.expires_at.floor - 1.second
      travel_to(order.expires_at + 1.minute) do
        twice = data(order, time: paid)
        2.times do
          notify(order, twice)
          assert_response :success
        end
        assert_equal [ "pending_confirmation", "paid", 15300, paid ], order.reload.values_at(:status, :payment_status, :paid, :paid_at)
        assert_equal "notify", order.details.dig("assignment", "handoff")
        assert_equal "held", order.details.dig("assignment", "hold", "status")
        assert_nil order.taker_id
        assert_equal "used", coupon.reload.state
        assert_equal 1, PointOperation.where(kind: "spend").count
        assert_equal 1, Log.where(target_type: "Order", target_id: order.id, action: "appointment.paid").count
        assert_equal "paid", @pay.query!(order.id)[:payment_status]
        assert_raises(Payments::Error) { @pay.checkout!(order.id) }
      end
    end
  end

  test "a settled cash appointment changes time on the same payment and ignores the old notification and timeout" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday => [ { start: "08:00", end: "19:00" } ] } } })
    agent = create_authorized_admin!(username: "cashdesk", role: "customer_service")
    row = submit
    start(row)
    payload = data(row)
    notify(row, payload)
    assert_response :success
    Appointments::Dispatch.direct!(row.id)
    prior = row.reload.assignment.fetch("attempt_no")
    facts = row.attributes.slice("order_no", "payment_no", "payment", "paid", "paid_at", "checkout", "snapshot", "app_id")
    flow = Appointments::Change
    at = @at + 3.hours
    flow.request!(@b, row.id, version: row.lock_version, kind: "reschedule", at: at)
    choice = flow.options(agent, row.id, version: row.reload.lock_version, at: at).sole
    flow.propose!(agent, row.id, version: row.lock_version, ticket: choice.ticket)
    response = flow.receive!(@a, row.id, version: row.reload.lock_version)
    flow.respond!(@b, row.id, version: response[:version], decision: :agree)
    Appointments::Dispatch.expire!(row.id, prior)
    notify(row, payload)
    assert_response :success
    assert_equal facts, row.reload.attributes.slice(*facts.keys)
    refute_equal prior, row.assignment["attempt_no"]
    assert_equal "invited", row.assignment["status"]
    assert_equal at, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:start_at]
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.paid").count
  end

  test "expired unattempted cash closes locally once and restores its own frozen benefits" do
    grant_points(500)
    coupon = voucher
    order = submit(choice: "coupon", coupon_id: coupon.id, use_points: true)
    travel_to(order.expires_at + 1.minute) do
      assert_raises(Payments::Error) { @pay.checkout!(order.id) }
      2.times { assert_empty Appointments::PaymentSweep.run }
      assert_nil order.reload.payment_no
      assert_equal [ "closed", "cancelled" ], order.values_at(:payment_status, :status)
      assert_equal "released", order.details.dig("assignment", "hold", "status")
      assert_equal "available", coupon.reload.state
      assert_equal 0, Points::Book.read(@buyer).held
      assert_equal 1, PointOperation.where(kind: "release").count
    end
  end

  test "an unresolved payment without a traceable number cannot release a reservation" do
    order = submit
    order.update!(payment_status: "paying")
    travel_to(order.expires_at + 1.minute) do
      assert_empty Appointments::PaymentSweep.run
      assert_equal "review", order.reload.payment_label_key
      assert_equal "held", order.details.dig("assignment", "hold", "status")
    end
  end

  test "cashier cancellation, timeout and an ambiguous close cannot free the original reservation" do
    order = submit
    start(order)
    @state = "USERPAYING"
    stub_query(order) { @state == "offline" ? raise(Faraday::TimeoutError) : data(order, state: @state) }
    assert_equal "paying", @pay.query!(order.id)[:payment_status]
    assert_equal "paying", order.reload.payment_label_key
    assert Order.by_payment("paying").exists?(id: order.id)
    assert_not Order.by_payment("review").exists?(id: order.id)
    assert_raises(Payments::Error) { @pay.checkout!(order.id) }
    @state = "offline"
    assert_raises(Payments::Unavailable) { @pay.query!(order.id) }
    assert_equal "held", order.reload.details.dig("assignment", "hold", "status")
    @state = "NOTPAY"
    assert_equal "unpaid", @pay.query!(order.id)[:payment_status]
    assert_equal order.payment_no, @pay.checkout!(order.id)[:payment_no]
    closes = 0
    stub_close(order) { closes += 1 }
    travel_to(order.expires_at + 10.seconds) do
      @pay.query!(order.id)
      assert_equal 1, closes
      assert_equal "paying", order.reload.payment_status
      assert_equal "closing", order.payment["issue"]
      assert_equal "held", order.details.dig("assignment", "hold", "status")
      @state = "CLOSED"
      @pay.query!(order.id)
      assert_equal "closed", order.reload.payment_status
      assert_equal "released", order.details.dig("assignment", "hold", "status")
      assert_equal 1, closes
    end
  end

  test "success crossing the close and late NOTPAY are idempotent even after a config rotation" do
    order = submit
    start(order)
    paid = order.expires_at.floor - 1.second
    original = order.payment.fetch("config_ref")
    configure("v2")
    assert_equal original, order.reload.payment["config_ref"]
    stub_query(order) { data(order, state: "NOTPAY") }
    stub_close(order) do
      notify(order, data(order, time: paid))
      assert_response :success
    end
    travel_to(order.expires_at + 1.minute) do
      assert_equal "paid", @pay.query!(order.id)[:payment_status]
      assert_equal "paid", order.reload.payment_status
      assert_equal 1, MarketingEvent.where(kind: "checkout", action: "settle").count
    end
  end

  test "bad payer, changed amount, conflicting transaction and provider discount never settle an unrelated order" do
    order = submit
    start(order)
    @paid = Time.current.floor
    invalid = data(order, time: @paid)
    invalid["payer"]["openid"] = "another"
    notify(order, invalid)
    assert_response :bad_request
    assert_equal "invalid", order.reload.payment["issue"]
    invalid = data(order, time: @paid)
    invalid["amount"]["total"] += 1
    notify(order, invalid)
    assert_response :bad_request
    notify(order, data(order, time: @paid))
    assert_response :success
    assert_equal "paid", order.reload.payment_status
    other = submit(key: "second", at: @at + 2.hours, person: nil, pending: true)
    assert_nil other.payment_no
    assert_raises(Payments::Error) { @pay.checkout!(other.id) }
    second = submit(key: "third", at: nil, person: nil)
    start(second, setup: false)
    notify(second, data(second))
    assert_response :bad_request
    assert_equal "conflict", second.reload.payment["issue"]
    assert_equal 0, second.paid
    third = submit(key: "fourth", at: nil, person: nil)
    start(third, setup: false)
    @transaction = "4200000000099"
    discounted = data(third)
    discounted["amount"]["payer_total"] = 0
    notify(third, discounted)
    assert_response :success
    assert_equal "cash", third.reload.payment["issue"]
    assert_equal "paying", third.payment_status
    assert_equal 0, third.payment["paid_cents"]
    assert_raises(Payments::Error) { @pay.checkout!(third.id) }
  end

  test "service failure after prepay keeps verified receipt and original worker for staff review" do
    row = submit
    start(row)
    @taker.update!(status: 4)
    assert_raises(Catalog::Error) { @pay.checkout!(row.id) }
    stub_query(row) { data(row) }
    assert_equal "paid", @pay.query!(row.id)[:payment_status]
    assert_equal "review", row.reload.details.dig("assignment", "handoff")
    assert_equal "held", row.details.dig("assignment", "hold", "status")
    assert_nil row.taker_id
  end

  test "cover requires the buyer confirmation, rechecks staff and reserves without redeeming the last card" do
    card = pass_card
    order = submit(choice: "card", card_id: card.id, bucket: "office")
    assert_raises(Patients::Denied) { Appointments::Payment.new(@c).cover!(order.id, ticket: @ticket) }
    assert_raises(Patients::Denied) { @pay.cover!(order.id, ticket: "wrong") }
    assert_raises(Payments::Error) { @pay.checkout!(order.id) }
    @taker.update!(status: 4)
    assert_raises(Catalog::Error) { @pay.cover!(order.id, ticket: @ticket) }
    assert_equal "pending_settlement", order.reload.status
    @taker.update!(status: 1)
    2.times { Appointments::Payment.new(@b).cover!(order.id, ticket: @ticket) }
    assert_equal [ "covered", nil, nil, 0 ], order.reload.values_at(:payment_status, :paid_at, :payment_no, :paid)
    assert_equal "held", order.details.dig("assignment", "hold", "status")
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    assert_equal 1, Log.where(action: "appointment.covered").count
    assert_not order.update(payment_status: "unpaid", payment: {})
  end

  test "full coupon and points settle only once with no cash transaction, deadline, or platform hold" do
    coupon = voucher(@service.price)
    order = submit(choice: "coupon", coupon_id: coupon.id, person: nil)
    2.times { @pay.cover!(order.id, ticket: @ticket) }
    assert_equal "used", coupon.reload.state
    assert_equal "dispatch", order.reload.details.dig("assignment", "handoff")
    assert_nil order.details.dig("assignment", "hold")
    @service.update!(rules: @service.rules.merge("points" => { "cap" => 100 }))
    @values[:service_version] = @service.lock_version
    grant_points(18800)
    points = submit(key: "other", use_points: true, person: nil, at: nil)
    @pay.cover!(points.id, ticket: @ticket)
    assert_equal "time", points.reload.details.dig("assignment", "handoff")
    assert_equal 0, Points::Book.read(@buyer).held
    assert_nil points.expires_at
    assert_nil points.payment_no
  end

  test "finance, order and log projections use current grants and never include payment credentials" do
    buyer = create_authorized_admin!(username: "payment1", role: "operator")
    desk = create_authorized_admin!(username: "desk1", role: "customer_service")
    admin = create_authorized_admin!(username: "main1")
    row = submit
    start(row)
    notify(row, data(row))
    assert_response :success
    sign_in desk
    get admins_payment_records_path
    assert_response :forbidden
    get admins_order_path(row)
    assert_response :ok
    assert_select "#amount", text: /付款时间/
    assert_select "dd", text: "待通知指定人员"
    assert_not_includes response.body, @transaction
    sign_in buyer
    [ row.order_no, row.payment_no, @transaction ].each do |number|
      get admins_payment_records_path(q: number, date_range: Date.current.iso8601)
      assert_response :ok
      assert_select "tbody tr", count: 1
      assert_select ".modal a[href=?][target='_blank'][rel~='noopener']", admins_order_path(row), count: 1
      assert_select ".modal [data-bs-toggle='clipboard'][aria-label]", count: 3
      assert_select ".modal .alert", count: 0
      assert_select ".modal-body", text: /#{row.order_no}.*#{row.payment_no}.*#{@transaction}.*188 元/m
      refute_match(/#{@identity.openid}|#{row.payment["config_ref"]}|wx_test_prepay/, response.body)
    end
    get admins_refund_records_path(q: row.payment_no, status: "processing")
    assert_response :ok
    assert_select "tbody tr", count: 0
    get admins_order_path(row)
    assert_response :ok
    Setting.find_by!(key: "admin_user_access:#{buyer.id}").delete
    get admins_payment_records_path(q: row.order_no)
    assert_not_includes response.body, @transaction
    assert_select ".modal a[href=?]", admins_order_path(row), count: 0
    get admins_order_path(row)
    assert_response :forbidden
    sign_in admin
    log = Log.find_by!(target_type: "Order", target_id: row.id, action: "appointment.paid")
    get admins_operation_log_path(log)
    assert_response :ok
    assert_includes response.body, row.order_no
    refute_match(/#{@identity.openid}|#{row.payment["config_ref"]}|#{@transaction}|wx_test_prepay/, response.body)
  end

  test "zero, pending settlement and covered do not appear under unpaid across linked views" do
    desk = create_authorized_admin!(username: "desksettle", role: "customer_service")
    sign_in desk
    order = submit(choice: "card", card_id: pass_card.id, bucket: "office")
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |filters|
      get admins_orders_path(filters.merge(payment_status: "settling"))
      assert_select "td[data-label='支付状态'] .badge", text: "待权益结清"
      get admins_orders_path(filters.merge(payment_status: "unpaid"))
      assert_select "tbody tr", count: 0
    end
    @pay.cover!(order.id, ticket: @ticket)
    get admins_order_path(order)
    assert_select "#amount .badge", text: "权益结清"
    assert_select "#amount .badge", text: "待核销"
    assert_select "#amount .badge", text: "未支付", count: 0
    assert_select "#amount", text: /结清时间/
  end

  test "an agreed plan binds its original worker, price and coordinated payment start" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 35))
    user = Appointments::CoordinatedCheckout.new(@b)
    order = submit(person: nil, at: @at + 4.hours, pending: true)
    desk = create_authorized_admin!(username: "deskpay", role: "customer_service")
    flow = Appointments::Coordination
    item = flow.options(desk, order.id, version: 0, at: @at).sole
    order = flow.propose!(desk, order.id, version: 0, ticket: item.ticket)
    proposal = flow.receive!(@b, order.id, version: order.lock_version)
    order = flow.respond!(@b, order.id, version: proposal.version, decision: :agree)
    sign_in desk
    get admins_orders_path(q: order.order_no)
    assert_select 'td[data-label="办理进度"]', text: "已选安排，待核价"
    @service.update!(price: 22200)
    travel_to(20.minutes.from_now) do
      quote = user.preview(order.id, version: order.lock_version)
      order = user.confirm!(order.id, version: order.lock_version, ticket: quote.ticket)
      assert_equal 18800, order.payable
      assert_equal 15.minutes.from_now, order.expires_at
      get admins_orders_path(q: order.order_no)
      assert_select 'td[data-label="办理进度"]', text: "已确认方案"
      start(order)
      notify(order, data(order))
      assert_response :success
      assert_equal "notify", order.reload.details.dig("assignment", "handoff")
      get admins_orders_path(q: order.order_no, material: "unconfirmed")
      assert_select 'td[data-label="办理进度"]', text: "待核清单"
      get admins_order_path(order)
      assert_select "#coordination", text: /已确认方案/
      assert_equal @taker.id, order.coordination["taker_id"]
      Appointments::Dispatch.direct!(order.id)
      assert_equal @taker.id, order.reload.taker_id
      assert_equal "direct", order.assignment["kind"]
      assert_equal "converted", order.assignment.dig("hold", "status")
      assert_equal 18800, order.paid
    end
  end

  test "failure to log a successful payment rolls back all mutations before retry" do
    coupon = voucher
    order = submit(choice: "coupon", coupon_id: coupon.id)
    start(order)
    result = data(order)
    failure = ->(row) { raise "rollback" if row.action == "appointment.paid" }
    begin
      Log.set_callback(:create, :before, failure)
      notify(order, result)
      assert_response :service_unavailable
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_nil order.reload.payment["transaction_no"]
    assert_equal "unpaid", order.payment_status
    assert_equal "held", coupon.reload.state
    assert_empty MarketingEvent.where(kind: "checkout", action: "settle")
    notify(order, result)
    assert_response :success
    assert_equal "used", coupon.reload.state
  end

  test "late payment time and a contradictory receipt after confirmed close are flagged without automatic dispatch" do
    order = submit
    start(order)
    second = submit(key: "next", at: nil, person: nil)
    start(second, setup: false)
    stub_query(second) { data(second, state: "CLOSED") }
    travel_to(second.expires_at + 1.minute) do
      notify(order, data(order))
      assert_response :success
      assert_equal "time", order.reload.payment["issue"]
      assert_equal "held", order.details.dig("assignment", "hold", "status")
      assert_equal "closed", @pay.query!(second.id)[:payment_status]
      @transaction = "123412341234"
      notify(second, data(second, time: second.expires_at - 3.seconds))
      assert_response :success
      assert_equal "late", second.reload.payment["issue"]
      assert_equal "closed", second.payment_status
      assert_equal @transaction, second.payment["transaction_no"]
    end
  end

  test "a receipt after closure is visible for review without reporting zero or restoring the hold" do
    order = submit
    start(order)
    stub_query(order) { data(order, state: "CLOSED") }
    travel_to(order.expires_at + 1.minute) do
      assert_equal [ "closed", 0, false ], @pay.query!(order.id).values_at(:payment_status, :paid, :review)
      assert_equal "closed", order.reload.payment_label_key
      assert Order.by_payment("closed").exists?(id: order.id)
      receipt = data(order, time: order.expires_at.floor - 1.second)
      2.times do
        notify(order, receipt)
        assert_response :success
      end
      assert_equal [ "cancelled", "closed", 0 ], order.reload.values_at(:status, :payment_status, :paid)
      assert_equal "released", order.details.dig("assignment", "hold", "status")
      assert_nil order.details.dig("assignment", "handoff")
      assert_equal 1, Log.where(target_type: "Order", target_id: order.id, action: "appointment.review").count
      assert_equal [ "closed", nil, true ], @pay.query!(order.id).values_at(:payment_status, :paid, :review)
      assert_review_views(order, "待核实", "已关闭")
      sign_in create_authorized_admin!(username: "latefinance", role: "operator")
      get admins_payment_records_path(q: order.order_no)
      assert_select "tbody tr", count: 1
      assert_select ".modal-body", text: /待核账.*实付现金\s*188 元/m
    end
  end

  test "conflicting evidence flags a settled payment without losing its verified amount on replay" do
    order = submit
    start(order)
    receipt = data(order)
    notify(order, receipt)
    assert_response :success
    assert_equal [ "paid", 18800, false ], @pay.query!(order.id).values_at(:payment_status, :paid, :review)
    assert Order.by_payment("paid").exists?(id: order.id)
    notify(order, receipt.merge("transaction_id" => "420000000000000009999"))
    assert_response :bad_request
    notify(order, receipt)
    assert_response :success
    assert_equal [ "paid", 18800, true ], @pay.query!(order.id).values_at(:payment_status, :paid, :review)
    assert_equal @transaction, order.reload.payment["transaction_no"]
    assert_equal 1, Log.where(target_type: "Order", target_id: order.id, action: "appointment.paid").count
    assert_equal 1, MarketingEvent.where(kind: "checkout", action: "settle").count
    assert_review_views(order, "188 元", "已支付")
  end

  test "real payment result on an untimed order hands off without a second collection or notification" do
    agent = create_authorized_admin!(username: "afterpay", role: "operator")
    order = submit(at: nil)
    start(order)
    receipt = data(order)
    notify(order, receipt)
    assert_response :success
    assert_equal "time", order.reload.details.dig("assignment", "handoff")
    original = order.attributes.slice("paid", "paid_at", "payment", "checkout", "snapshot", "expires_at")
    flow = Appointments::Scheduling
    slot = flow.preview(agent, order.id, version: order.lock_version, at: @at)
    flow.confirm!(agent, order.id, version: order.lock_version, ticket: slot.ticket)
    notify(order, receipt)
    assert_response :success
    assert_equal original, order.reload.attributes.slice(*original.keys)
    assert_equal @at, order.scheduled_at
    assert_equal "notify", order.details.dig("assignment", "handoff")
    assert_equal 1, MarketingEvent.where(kind: "checkout", action: "settle").count
    assert_equal 1, Log.where(action: "appointment.time_set").count
    assert_nil order.taker_id
  end

  %w[assist cancel].each do |operation|
    test "cash receipt stays intact on verified #{operation} with no redemption" do
      @service.update!(rules: @service.rules.merge("required_documents" => []))
      @values[:service_version] = @service.lock_version
      order = submit
      start(order)
      notify(order, data(order))
      assert_response :success
      Appointments::Dispatch.direct!(order.id)
      session = appointment_session(@apps.last, @worker)
      agent = create_authorized_admin!(username: "cashdesk", role: "customer_service")
      flow = Appointments::Fulfillment
      attempt = order.reload.assignment.fetch("attempt_no")
      original = order.payment
      as_worker do
        Appointments::Dispatch.respond!(session, id: order.id, attempt: attempt, version: order.lock_version, answer: :accept)
        travel_to @at
        flow.check_in!(session, order.id, attempt: attempt, version: order.reload.lock_version, note: "大厅等候",
          missing: %w[location photo], reason: "禁拍且定位失败", place: "门诊大厅")
      end
      flow.handle!(agent, order.id, version: order.reload.lock_version, operation: "approve", checks: [ "arrival" ],
        note: "已核实到场", arrived_at: @at)
      flow.handle!(agent, order.id, version: order.reload.lock_version, operation: operation,
        checks: flow::CHECKS.fetch(operation), note: "电话核实双方，家人无法给码")
      assert_equal original, order.reload.payment
      assert_equal 18800, order.paid
      assert_equal 0, order.refunded
      assert_equal "none", order.refund_status
      assert_empty PassEntry.where(number: order.order_no)
      if operation == "cancel"
        assert_equal "cancelled", order.status
        assert_equal 18800, order.details.dig("unfulfilled", "refund_due")
        sign_in agent
        get admins_order_path(order)
        assert_select "#amount", text: /全退待办理/
        assert_select "#fulfillment", text: /188 元，待办理/
      else
        assert_equal "in_service", order.status
      end
    end
  end

  test "duplicate receipts cannot issue twice" do
    order = submit
    start(order)
    receipt = data(order)
    2.times do
      notify(order, receipt)
      assert_response :success
      Appointments::Dispatch.direct!(order.id)
    end
    assert_equal @taker.id, order.reload.taker_id
    assert_equal "invited", order.assignment["status"]
    assert_equal 1, Log.where(action: "appointment.invited").count
    assert_equal 1, MarketingEvent.where(action: "settle").count
    assert_equal 18800, order.paid
  end

  test "a new lead time after confirmed cash payment does not interrupt the original invitation" do
    order = submit
    start(order)
    notify(order, data(order))
    assert_response :success
    assert_equal "paid", order.reload.payment_status
    original = order.attributes.slice("payment", "paid", "paid_at", "checkout", "snapshot", "scheduled_at")
    @service.update!(rules: @service.rules.merge("advance_booking" => 3.days.in_minutes.to_i))
    AppointmentDispatchWorker.new.perform(order.id)
    assert_equal "invited", order.reload.assignment["status"]
    assert_equal @taker.id, order.taker_id
    assert_equal original, order.attributes.slice(*original.keys)
    assert_equal 1, MarketingEvent.where(action: "settle").count
  end

  test "receipt discrepancy between payment and dispatch preserves money without inviting" do
    order = submit
    start(order)
    receipt = data(order)
    notify(order, receipt)
    notify(order, receipt.merge("transaction_id" => "4200000000091"))
    assert_response :bad_request
    2.times { AppointmentDispatchWorker.new.perform }
    assert order.reload.payment_review?
    assert_nil order.taker_id
    assert_equal 18800, order.paid
    assert_equal "held", order.assignment.dig("hold", "status")
    assert_empty Log.where(action: "appointment.invited")
  end

  test "payment discrepancy after preview blocks even a new lookup" do
    agent = create_authorized_admin!(username: "checkdesk", role: "customer_service")
    order = submit(at: nil, person: nil)
    start(order)
    notify(order, data(order))
    assert_response :success
    flow = Appointments::Scheduling
    slot = flow.preview(agent, order.id, version: order.reload.lock_version, at: @at)
    notify(order, data(order).merge("transaction_id" => "4200000000091"))
    assert_response :bad_request
    assert order.reload.payment_review?
    sign_in agent
    get admins_order_path(order)
    assert_response :success
    assert_select "#schedule", count: 0
    assert_select "dd", text: "待核账，暂停安排"
    get admins_orders_path(status: "awaiting_time")
    assert_select "tbody tr", count: 0
    assert_raises(Catalog::Error) { flow.confirm!(agent, order.id, version: order.lock_version, ticket: slot.ticket) }
    assert_raises(Catalog::Error) { flow.preview(agent, order.id, version: order.lock_version, at: @at) }
    assert_nil order.reload.scheduled_at
  end

  test "an interrupted prepay and revoked session cannot launch another cashier" do
    order = submit
    generate_payment_keys
    configure("v3")
    attempts = 0
    stub_wechat("v3", :post, "/v3/pay/transactions/jsapi") do
      attempts += 1
      raise Faraday::TimeoutError
    end
    assert_raises(Payments::Unavailable) { @pay.checkout!(order.id) }
    assert_equal "unknown", order.reload.payment["issue"]
    assert_raises(Payments::Error) { @pay.checkout!(order.id) }
    assert_equal 1, attempts
    @identity.update!(sessions: {})
    assert_raises(Patients::Denied) { @pay.query!(order.id) }
    stub_query(order) { data(order) }
    AppointmentPaymentWorker.new.perform
    assert_equal "paid", order.reload.payment_status
  end

  private

  def assert_review_views(order, amount, fact)
    sign_in create_authorized_admin!(username: "reviewdesk", role: "customer_service")
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |context|
      get admins_orders_path(context.merge(payment_status: "review"))
      assert_select "td[data-label='支付状态'] .badge", text: "待核账", count: 1
      get admins_orders_path(context.merge(payment_status: order.payment_status))
      assert_select "tbody tr", count: 0
      get admins_order_path(order, **context, payment_status: "review")
      assert_select "#amount .badge", text: "待核账"
      assert_select "#amount .alert", text: /#{fact}/
      assert_match(/实付金额 #{amount} 已退金额/, css_select("#amount").text.squish)
      assert_not_includes response.body, @transaction
    end
    get admins_payment_records_path
    assert_response :forbidden
  end

  def submit(key: "paying", at: @at, person: @taker.id, pending: false, **discount)
    input = { key: key, values: @values.merge(at: at, requested_taker_id: person, accept_coordination: pending) }
    @ticket = @intake.preview(**input, **discount).ticket unless pending
    @intake.record!(**input, ticket: (pending ? nil : @ticket))
  end

  def configure(version)
    setting = WechatPaySettings.new
    assert setting.save(payment_settings(version).merge("revision" => setting.revision), actor: nil), setting.errors.full_messages
  end

  def start(order, version = "v3", setup: true)
    @attempts = 0
    if setup
      generate_payment_keys
      configure(version)
      stub_wechat(version, :post, version == "v2" ? "/pay/unifiedorder" : "/v3/pay/transactions/jsapi") do |params|
        @attempts += 1
        saved = Order.find_by!(payment_no: params.fetch("out_trade_no"))
        assert_equal "in_flight", saved.payment["prepay_outcome"]
        if version == "v2"
          assert_equal saved.expires_at.strftime("%Y%m%d%H%M%S"), params["time_expire"]
          assert_equal saved.payable.to_s, params["total_fee"]
        else
          assert_equal saved.expires_at.floor, Time.iso8601(params.fetch("time_expire"))
          assert_equal saved.payable, params.dig("amount", "total")
        end
        { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay" }
      end
    end
    @pay.checkout!(order.id, client_ip: "127.0.0.1")
    order.reload
    assert_match Payments::NUMBER, order.payment_no
  end

  def data(order, state: "SUCCESS", time: Time.current.floor)
    base = { "out_trade_no" => order.payment_no, "trade_state" => state, "appid" => @mini_program.appid }
    if order.payment["version"] == "v2"
      base.merge("mch_id" => @merchant_id, "trade_type" => "JSAPI", "total_fee" => order.payable.to_s,
        "cash_fee" => order.payable.to_s, "openid" => @identity.openid,
        "transaction_id" => @transaction, "time_end" => time.strftime("%Y%m%d%H%M%S"))
    else
      base["mchid"] = @merchant_id
      return base unless state == "SUCCESS"
      base.merge("amount" => { "total" => order.payable, "payer_total" => order.payable, "currency" => "CNY", "payer_currency" => "CNY" },
        "trade_type" => "JSAPI", "payer" => { "openid" => @identity.openid }, "transaction_id" => @transaction,
        "success_time" => time.iso8601)
    end
  end

  def notify(order, data)
    body, headers = notification_packet(order.payment["version"], "payment", data)
    post api_wechat_payment_notification_path(version: order.payment["version"], config_ref: order.payment["config_ref"], kind: "payment"),
      params: body, headers: headers
  end

  def stub_query(order, &response)
    stub_wechat("v3", :get, "/v3/pay/transactions/out-trade-no/#{order.payment_no}?mchid=#{@merchant_id}", &response)
  end

  def stub_close(order, &response)
    stub_wechat("v3", :post, "/v3/pay/transactions/out-trade-no/#{order.payment_no}/close", status: 204, &response)
  end
end
