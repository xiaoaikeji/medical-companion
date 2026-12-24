require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol].each do |file|
  require_relative "../support/#{file}"
end

class AppointmentOvertimeTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include AppointmentCash
  include WechatHttpTest
  include WechatPayProtocol
  include Devise::Test::IntegrationHelpers

  setup do
    install_wechat_stubs
    prepare_appointments
    arrival_setup
    @service.update!(price: 29800, rules: @service.rules.merge("overtime" => { unit_minutes: 60, unit_cents: 5000 }))
    @mini_program = @apps.first
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @identity.update!(last_sign_in_at: Time.current)
    @pay = Appointments::Payment.new(@a)
    @intake = Appointments::Intake.new(@a)
    @transaction = "420000000000000000001"
    @owner = Appointments::Overtime.new(@a)
    @person = Appointments::Overtime.new(@session)
  end

  teardown { remove_wechat_stubs }

  test "cash service plus a separate verified charge changes only purchased time and original calendar" do
    serving(cash: true)
    original = @row.attributes.slice("payment", "order_no", "payment_no", "paid", "paid_at", "checkout", "snapshot")
    @service.update!(price: 38000, duration: 200, rules: @service.rules.except("overtime"))
    extra = reserve
    assert_equal @at + 250.minutes, ledger.expected_end
    assert_equal @at + 310.minutes, calendar[:extended_until]
    assert_equal 5000, extra.payable
    assert_equal @at + 250.minutes, extra.scheduled_at
    assert_not_equal extra.order_no, @row.order_no
    assert_raises(Patients::Denied) { Appointments::Payment.new(@c).checkout!(extra.id) }
    start(extra, setup: false)
    assert_raises(Patients::Denied) { Appointments::Payment.new(@b).query!(extra.id) }
    @transaction = @transaction.next
    2.times do
      notify(extra, data(extra))
      assert_response :success
    end
    assert_equal "scheduled", extra.reload.status
    assert_empty extra.fulfillment
    assert_nil extra.details["extra_hold"]
    assert_equal 34800, @row.paid + extra.paid
    assert_equal @at + 310.minutes, ledger.expected_end
    assert_equal @at + 310.minutes, calendar[:extended_until]
    assert_equal original, @row.reload.attributes.slice(*original.keys)
    assert_equal 1, Log.where(action: "appointment.extra_paid").count
    assert_equal 1, Log.where(action: "appointment.invited").count
    assert_empty MarketingEvent.where(number: extra.order_no)
    assert_raises(Catalog::Error) { enter(extra) }
    travel_to extra.scheduled_at
    enter(extra)
    assert_equal "in_service", extra.reload.status
    assert_equal Time.current, Time.zone.iso8601(extra.fulfillment["started_at"])
    travel_to @at + 310.minutes
    finish(extra)
    assert_equal "pending_completion", extra.reload.status
    refute extra.details["partial"]
    assert_nil extra.completed_at
    assert_equal "in_service", @row.reload.status
  end

  test "no implicit rounding, no employee self approval, stale, revoked or foreign requests" do
    @row = booked
    assert_raises(Catalog::Error) { preview }
    begin_service
    assert_raises(Patients::Denied) { @person.read(@row.id) }
    assert_raises(Patients::Denied) { Appointments::Overtime.new(@c).read(@row.id) }
    assert_raises(Patients::Denied) { Appointments::Overtime.new(@desk) }
    offer = preview(20)
    assert_equal [ 60, 5000 ], offer.values_at("minutes", "payable")
    assert_raises(Catalog::Error) { propose(offer, 20) }
    proposal = propose(offer)
    assert_raises(Patients::Denied) { @owner.agree!(@row.id, version: proposal) }
    assert_raises(Patients::Denied) { @owner.purchase!(@row.id, version: proposal) }
    as_worker { @person.decline!(@row.id, version: proposal) }
    assert_empty ledger.rows
    assert_raises(Catalog::Error) { propose(offer) }
    as_worker do
      info = @person.preview(@row.id, version: version, minutes: 60)
      revision = @person.propose!(@row.id, version: version, minutes: 60, ticket: info["ticket"])
      approved = Appointments::Overtime.new(@b).agree!(@row.id, version: revision)
      assert_raises(Patients::Denied) { @person.purchase!(@row.id, version: approved) }
      @identity.update!(sessions: {})
      assert_raises(Patients::Denied) { @owner.purchase!(@row.id, version: approved) }
      assert_empty ledger.rows
    end
  end

  test "card remains redeemed once across two segments, only unused segment can be fully refunded" do
    card = pass_card
    @row = booked(card: card)
    begin_service
    one = settle(reserve)
    two = settle(reserve, setup: false)
    assert_equal @at + 370.minutes, ledger.expected_end
    assert_equal 1, card.reload.pass_entries.size
    assert_equal 1, MarketingEvent.where(kind: "plan", action: "use").count
    assert_empty PointOperation.all
    assert_raises(Catalog::Error) { review(one, "unused") }
    travel_to one.scheduled_at
    enter(one)
    travel_to one.scheduled_at + 10.minutes
    finish(one)
    assert_raises(Catalog::Error) { review(one, "unused") }
    review(two, "unused")
    review(one, "partial")
    assert_equal 5000, two.reload.details.dig("extra_review", "refund_due")
    assert_nil one.reload.details.dig("extra_review", "refund_due")
    assert_equal "partial", one.details.dig("extra_review", "decision")
    assert_equal @at + 310.minutes, ledger.expected_end
    assert_equal "none", two.refund_status
    assert_equal 0, two.refunded
    assert_equal "confirmed", card.pass_entries.sole.state
    assert_equal "in_service", @row.reload.status
  end

  test "unattempted and cancelled payments close once without changing the original" do
    serving
    extra = reserve
    assert_raises(Catalog::Error) { preview }
    assert_raises(Patients::Denied) { as_worker { @person.cancel_payment!(@row.id, version: version, segment: extra.id) } }
    @owner.cancel_payment!(@row.id, version: version, segment: extra.id)
    assert_equal "closed", extra.reload.payment_status
    assert_nil extra.details["extra_hold"]
    second = reserve
    travel_to second.expires_at
    2.times { Appointments::PaymentSweep.check!(second.id) }
    assert_equal "closed", second.reload.payment_status
    assert_equal 2, Log.where(action: "appointment.extra_closed").count
    assert_equal ledger.expected_end, calendar[:extended_until] || calendar[:end_at]
  end

  test "month shows the scoped segments once and marks each occupied date until the exclusive end" do
    serving
    bought = settle(reserve)
    hold = reserve
    agent = create_authorized_admin!(username: "calendar", role: "operator")
    sign_in agent
    get schedule_admins_taker_path(@taker, month: @at.to_date.iso8601)
    assert_response :ok
    assert_select "button[data-bs-target='#extra-slots']", text: "加时占用（2）"
    assert_select "#extra-slots.modal .modal-dialog-scrollable tbody tr", count: 2
    assert_equal [ "已购加时", "临时保留" ], css_select("#extra-slots td .badge").map(&:text)
    assert_equal [ "13:10–14:10", "14:10–15:10" ], css_select("#extra-slots td:nth-child(2)").map { |cell| cell.text.strip }
    [ bought, hold ].each do |segment|
      assert_select "#extra-slots a[href=?][target='_blank'][rel~='noopener']", admins_order_path(@row, anchor: "extra-#{segment.id}")
    end
    assert_equal({ "paid" => 1, "held" => 1 }, overtime_days.fetch(@at.to_date.iso8601))

    # Calendar projection fixtures spanning New Year, including a midnight checkout.
    last = @at.to_date.end_of_year
    bought.update_columns(scheduled_at: last.in_time_zone.change(hour: 23))
    hold.update_columns(scheduled_at: last.in_time_zone.change(hour: 23, min: 30))
    get schedule_admins_taker_path(@taker, month: last.iso8601)
    assert_equal({ last.iso8601 => { "paid" => 1, "held" => 1 } }, overtime_days)
    assert_select "#extra-slots tbody tr:last-child", text: %r{12/31.*#{last.year + 1}/01/01.*23:30\s*至 00:30}m
    path = schedule_admins_taker_path(@taker, month: last.tomorrow.iso8601)
    get path
    assert_equal({ last.tomorrow.iso8601 => { "held" => 1 } }, overtime_days)
    assert_select "#extra-slots tbody tr", count: 1
    assert_select "#extra-slots tbody tr", text: %r{#{last.year}/12/31.*01/01}m

    get schedule_admins_taker_path(@taker, month: last.advance(months: 2).iso8601)
    assert_empty overtime_days
    assert_select "#extra-slots, [data-bs-target='#extra-slots']", count: 0
    Setting.find_by!(key: "admin_user_access:#{agent.id}").delete
    get path
    assert_response :forbidden
    assert_select "#taker-calendar, #extra-slots, [data-bs-target='#extra-slots']", count: 0
  end

  test "every list groups children once, finance links both ways and stale review cannot change the payment" do
    serving(cash: true)
    row = settle(reserve, setup: false)
    agent = create_authorized_admin!(username: "cashier", role: "super_admin")
    sign_in agent
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |context|
      query = context.merge(extra: "scheduled", q: row.order_no, status: "in_service")
      get admins_orders_path(query)
      assert_response :success
      assert_select "tbody tr", count: 1
      assert_select "td[data-label='订单编号']", text: @row.order_no
      get admins_order_path(@row, **query)
      assert_select "#overtime", text: /348 元/
      assert_select "#fulfillment", text: /14:10/
      assert_select "#extra-#{row.id}", text: /已付待履行/
      assert_select "a[href=?]", admins_orders_path(query)
      refute_includes response.body, row.payment.fetch("config_ref")
      get admins_order_path(row, **context)
      assert_redirected_to admins_order_path(@row, **context, anchor: "extra-#{row.id}")
    end
    get admins_payment_records_path(q: @row.order_no)
    assert_select "tbody tr", count: 2
    assert_equal [ @row.order_no, row.order_no ].sort, css_select("tbody td:nth-child(2)").map { |td| td.text.strip }.sort
    assert_select "tr:has(button[data-bs-target='#record-#{row.id}']) td.receipt-duration", text: "60 分钟"
    assert_select "tr:has(button[data-bs-target='#record-#{@row.id}']) td.receipt-duration", text: "—"
    assert_select "#record-#{row.id}", text: /加时补款/
    assert_select "#record-#{row.id} a[href=?]", admins_order_path(@row, anchor: "extra-#{row.id}")
    get schedule_admins_taker_path(@taker, month: @at.to_date.iso8601)
    assert_select "#extra-slots", text: /14:10/
    get admins_operation_log_path(Log.find_by!(action: "appointment.extra_paid"))
    assert_select "a[href=?]", admins_order_path(@row, anchor: "overtime")
    assert_includes response.body, row.order_no
    sign_in @desk
    input = { version: version, decision: "unused", review_note: "本段未使用，双方确认", segment: row.id }
    post overtime_review_admins_order_path(@row), params: input
    assert_equal "scheduled", row.reload.status
    input[:checks] = %w[usage receipt]
    2.times { post overtime_review_admins_order_path(@row, extra: "scheduled", page: 2), params: input }
    assert_redirected_to admins_order_path(@row, extra: "scheduled", page: 2, anchor: "overtime")
    assert_equal 1, Log.where(action: "appointment.extra_unused").count
    assert_equal "cancelled", row.reload.status
    assert_equal 5000, row.paid
    assert_equal 0, row.refunded
    assert_equal @at + 250.minutes, ledger.expected_end
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").update!(settings: { app_ids: [] })
    post overtime_review_admins_order_path(@row), params: input
    assert_response :forbidden
  end

  test "pending query, unknown close, confirmed close and late success never add minutes twice" do
    serving
    row = reserve
    start(row)
    state = "USERPAYING"
    stub_query(row) { state == "offline" ? raise(Faraday::TimeoutError) : data(row, state: state) }
    assert_equal "paying", @pay.query!(row.id)[:payment_status]
    state = "offline"
    assert_raises(Payments::Unavailable) { @pay.query!(row.id) }
    assert_equal @at + 310.minutes, calendar[:extended_until]
    state = "NOTPAY"
    stub_close(row) { }
    travel_to row.expires_at + 1.minute
    @pay.query!(row.id)
    assert_equal "closing", row.reload.payment["issue"]
    assert_equal 0, ledger.minutes
    assert_equal @at + 310.minutes, calendar[:extended_until]
    state = "CLOSED"
    @pay.query!(row.id)
    assert_equal "closed", row.reload.payment_status
    assert_nil row.details["extra_hold"]
    notify(row, data(row, time: row.expires_at - 1.minute))
    assert_equal "late", row.reload.payment["issue"]
    assert_equal 0, ledger.minutes
    assert_raises(Catalog::Error) { preview }
  end

  %w[conflict ended revoked amount time].each do |obstacle|
    test "verified receipt with #{obstacle} preserves evidence and never extends" do
      serving
      row = reserve
      start(row)
      case obstacle
      when "conflict"
        @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday => [ { start: "07:00", end: "13:30" } ] } } })
      when "ended"
        @row.reload.update!(status: "pending_completion", details: @row.details.deep_merge("fulfillment" => { "ended_at" => Time.current.iso8601 }))
      when "revoked"
        @worker.update!(status: "disabled")
      when "time"
        travel_to row.expires_at + 1.minute
      end
      payload = data(row)
      payload["amount"]["payer_total"] -= 1 if obstacle == "amount"
      2.times do
        notify(row, payload)
        assert_response :success
      end
      assert_equal @transaction, row.reload.payment["transaction_no"]
      assert_equal 0, ledger.minutes
      if obstacle.in?(%w[time amount])
        assert row.payment_review?
        assert row.details["extra_hold"]
      else
        assert_equal 5000, row.paid
        assert_equal "review", row.details["extension_state"]
        assert_nil row.details["extra_hold"]
      end
      assert_empty row.fulfillment
      sign_in @desk
      get admins_orders_path(extra: "review")
      assert_select "td[data-label='订单编号']", text: @row.order_no
    end
  end

  test "late callback for timely payment and logging failure can be retried on the original number" do
    serving
    row = reserve
    start(row, "v2")
    payload = data(row)
    travel_to row.expires_at + 1.minute
    failure = ->(log) { raise "rollback" if log.action == "appointment.extra_paid" }
    begin
      Log.set_callback(:create, :before, failure)
      notify(row, payload)
      assert_response :service_unavailable
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_nil row.reload.payment["transaction_no"]
    assert row.details["extra_hold"]
    assert_equal 0, ledger.minutes
    notify(row, payload)
    assert_response :success
    assert_equal 60, ledger.minutes
  end

  test "qualification must last until the new end and must survive agreement and checkout" do
    serving
    proposed = propose(preview)
    skill = Skill.create!(kind: 1, enabled: true, name: "手语")
    ServiceSkill.replace!(@service, [ [ skill.id ] ])
    @service.update!(rules: @service.rules.merge("no_skill_required" => false))
    ability = @taker.taker_skills.create!(skill: skill, status: 1, expires_at: @at + 310.minutes - 1.second)
    as_worker { assert_raises(Catalog::Error) { @person.agree!(@row.id, version: proposed) } }
    ability.update!(expires_at: @at + 310.minutes)
    ok = as_worker { @person.agree!(@row.id, version: proposed) }
    row = Order.find(@owner.purchase!(@row.id, version: ok))
    @taker.update!(audit: { blocked_service_ids: [ @service.id ] })
    assert_raises(Catalog::Error) { @pay.checkout!(row.id) }
    assert_nil row.reload.payment_no
    assert_equal "in_service", @row.reload.status
  end

  test "travel and patient conflicts are checked even in another application" do
    @row = booked
    other = booked(key: "other", at: @at + 315.minutes)
    begin_service
    assert_raises(Appointments::Matching::Conflict) { preview }
    other.update!(taker: nil, status: "pending_confirmation", scheduled_at: @at + 300.minutes, details: other.details.merge("assignment" => {}))
    error = assert_raises(Appointments::Matching::Conflict) { preview }
    assert_match(/服务对象/, error.message)
    assert_empty ledger.rows
  end

  test "missing original terms cannot be replaced with current pricing" do
    @service.update!(rules: @service.rules.except("overtime"))
    serving
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 1, unit_cents: 100 }))
    assert_raises(Catalog::Error) { preview(20) }
    assert_empty ledger.rows
  end

  test "an invalid existing service reaches the original review queue without creating a payment" do
    serving
    @taker.update!(audit: { blocked_service_ids: [ @service.id ] })
    assert_raises(Appointments::OvertimeRules::ExistingConflict) { preview }
    assert @row.reload.details["overtime_problem"]
    assert_empty ledger.rows
    sign_in @desk
    get admins_orders_path(extra: "review")
    assert_select "td[data-label='办理进度']", text: /原服务待核实/
    get admins_order_path(@row)
    assert_select "#overtime", text: /原服务需客服核实/
    @taker.update!(audit: {})
    propose(preview)
    assert_nil @row.reload.details["overtime_problem"]
  end

  test "twenty minutes is an exact selectable quantity at the original minute rate" do
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 1, unit_cents: 100 }))
    serving
    offer = preview(20)
    assert_equal [ 20, 2000 ], offer.values_at("minutes", "payable")
    proposed = propose(offer, 20)
    ok = as_worker { @person.agree!(@row.id, version: proposed) }
    @owner.decline!(@row.id, version: ok)
    assert_empty ledger.rows
    assert_raises(Catalog::Error) { @owner.purchase!(@row.id, version: ok) }
  end

  test "successful payment closing race preserves one extension despite an old unpaid reply" do
    serving
    extra = reserve
    start(extra)
    paid = extra.expires_at.floor - 1.second
    stub_query(extra) { data(extra, state: "NOTPAY") }
    stub_close(extra) do
      notify(extra, data(extra, time: paid))
      assert_response :success
    end
    travel_to extra.expires_at + 30.seconds
    assert_equal "paid", @pay.query!(extra.id)[:payment_status]
    assert_equal 60, ledger.minutes
    assert_equal 1, Log.where(action: "appointment.extra_paid").count
    assert_nil extra.reload.details["extra_hold"]
  end

  test "supplement is not independently bookable and cannot be moved to another service" do
    serving
    row = reserve
    assert_raises(Patients::Denied) { @owner.read(row.id) }
    assert_raises(Patients::Denied) { @pay.cover!(row.id, ticket: "invalid") }
    refute row.update(details: row.details.merge("parent_order_id" => row.id))
    refute row.reload.update(scheduled_at: row.scheduled_at + 1.hour)
    assert_nil row.reload.taker_id
    assert_empty row.assignment
    assert_nil row.details["materials"]
    assert_nil row.checkout["coupon_id"]
    assert_nil row.checkout["points"]
    assert_nil row.checkout["card_id"]
    assert_equal @taker.id, row.checkout["worker_id"]
  end

  test "partial review is atomic and never consumes a second segment or issues a refund" do
    serving
    row = settle(reserve)
    travel_to row.scheduled_at
    enter(row)
    travel_to row.scheduled_at + 10.minutes
    finish(row)
    fail_review = ->(log) { raise "log" if log.action == "appointment.extra_partial" }
    before = version
    begin
      Log.set_callback(:create, :before, fail_review)
      assert_raises(RuntimeError) { review(row, "partial") }
    ensure
      Log.skip_callback(:create, :before, fail_review)
    end
    assert_equal before, version
    assert_nil row.reload.details["extra_review"]
    review(row, "partial")
    assert_equal row.payment_no, row.reload.details.dig("extra_review", "payment_no")
    assert_equal 0, row.refunded
    assert_raises(Catalog::Error) { review(row, "partial") }
  end

  test "authorization withdrawn while the channel is open prevents extension without losing cash" do
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1 ]))
    @row = booked
    Appointments::Materials.confirm!(@desk, @row.id, version: version, required: [ 1 ], to_view: [ 1 ])
    owner = Patients::OrderAccess.new(@b)
    owner.decide!(@row.id, type: 1, allow: true, ticket: owner.review(@row.id)[:ticket])
    begin_service
    row = reserve
    start(row)
    owner.decide!(@row.id, type: 1, allow: false, ticket: owner.review(@row.id)[:ticket])
    notify(row, data(row))
    assert_response :success
    assert_equal 5000, row.reload.paid
    assert_equal "review", row.details["extension_state"]
    assert_equal 0, ledger.minutes
  end

  private

  def overtime_days
    JSON.parse(css_select("#taker-calendar").sole["data-days"]).transform_values { |day| day["overtime"] }.compact
  end

  def serving(cash: false)
    if cash
      @values[:service_version] = @service.lock_version
      @row = submit
      start(@row)
      notify(@row, data(@row))
      assert_response :success
      Appointments::Dispatch.direct!(@row.id)
      as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    else
      @row = booked
    end
    begin_service
  end

  def begin_service
    travel_to @at + 10.minutes
    confirmed(@row.reload)
    as_worker { assert_equal :started, verify(@row, read_code(@row)) }
    @row.reload
  end

  def preview(minutes = 60) = @owner.preview(@row.id, version: version, minutes: minutes)
  def propose(info, minutes = 60) = @owner.propose!(@row.id, version: version, minutes: minutes, ticket: info.fetch("ticket"))
  def ledger = Appointments::OvertimeLedger.new(@row.reload)
  def calendar = Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole
  def version = @row.reload.lock_version

  def reserve
    offer = propose(preview)
    ok = as_worker { @person.agree!(@row.id, version: offer) }
    Order.find(@owner.purchase!(@row.id, version: ok))
  end

  def settle(extra, setup: true)
    start(extra, setup: setup)
    @transaction = @transaction.next
    notify(extra, data(extra))
    assert_response :success
    assert_equal "paid", extra.reload.payment_status
    extra
  end

  def enter(row) = as_worker { @person.enter!(@row.id, version: version, segment: row.id) }
  def finish(row) = as_worker { @person.finish!(@row.id, version: version, segment: row.id) }

  def review(row, decision)
    Appointments::OvertimeReview.record!(@desk, @row.id, version: version, segment: row.id, decision: decision,
      checks: %w[usage receipt], note: "已向双方核实实际服务情况与交易")
  end
end
