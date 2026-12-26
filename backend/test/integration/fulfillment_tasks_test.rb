require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class FulfillmentTasksTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include Devise::Test::IntegrationHelpers

  Dispatch = Appointments::Dispatch
  Coordination = Appointments::Coordination
  Change = Appointments::Change
  Leave = Appointments::Leave

  setup do
    travel_to Time.zone.local(2026, 12, 13, 9)
    prepare_appointments
    arrival_setup
    sign_in @desk
  end

  test "platform selection, invitation, automatic withdrawal and redispatch never revive an earlier round" do
    row = platform
    assert_tasks "dispatch"
    invite(row)
    first = row.assignment["attempt_no"]
    travel_to row.invitation_due - 1.second
    assert_tasks
    travel 1.second
    assert_tasks "timeout"
    check_link(row, "booking", "timeout", "dispatch")
    2.times { Dispatch.expire!(row.id, first) }
    assert_tasks "timeout"
    get admins_tasks_path(q: first)
    assert_select "tbody tr", count: 1, text: /派单超时/
    invite(row.reload)
    refute_equal first, row.assignment["attempt_no"]
    Dispatch.expire!(row.id, first)
    assert_tasks
    as_worker { Dispatch.respond!(@session, id: row.id, **current(row), answer: :decline, reason: "time") }
    assert_tasks "vacant"
    get admins_tasks_path(q: first)
    assert_select "tbody tr", count: 0
    invite(row.reload)
    as_worker { Dispatch.respond!(@session, id: row.id, **current(row), answer: :accept) }
    travel 1.hour
    assert_tasks
  end

  test "direct timeout switches to the original change panel and an unanswered new proposal is not a second task" do
    row = booked(accept: false)
    travel_to row.invitation_due
    assert_tasks "timeout"
    Dispatch.expire!(row.id, row.assignment["attempt_no"])
    check_link(row, "booking", "timeout", "change")
    propose(Change, row.reload, @at.tomorrow)
    assert_tasks
    Change.receive!(@a, row.id, version: row.lock_version)
    travel 60.minutes
    assert_tasks "reply"
    Change.expire!(row.id)
    assert_tasks "review"
    Change.resolve!(@desk, row.id, version: row.reload.lock_version, operation: "refund", origin: "worker", note: "无法履约")
    assert_tasks
  end

  test "unpaid coordination requires an explicit request and a received proposal before timing the reply" do
    row = waiting
    assert_tasks "coordinate"
    get admins_tasks_path(desk: "booking", issue: "coordinate")
    assert_select "td[data-label=发生时间]", text: row.created_at.strftime("%Y-%m-%d %H:%M")
    check_link(row, "booking", "coordinate", "coordination")
    propose(Coordination, row, @at)
    travel 70.minutes
    assert_tasks
    Coordination.receive!(@b, row.id, version: row.lock_version)
    travel 60.minutes - 1.second
    assert_tasks
    travel 1.second
    assert_tasks "reply"
    check_link(row, "booking", "reply", "coordination")
    Coordination.expire!(row.id, version: row.reload.lock_version)
    assert_equal "cancelled", row.reload.status
    assert_tasks
  end

  test "a missing deadline or a superseded change cannot start the user reply timer" do
    row = booked
    propose(Change, row, @at.tomorrow)
    Change.receive!(@a, row.id, version: row.lock_version)
    plan = row.reload.details.fetch("change")
    travel 61.minutes
    assert_tasks "reply"
    row.update!(details: row.details.merge("change" => plan.except("due")))
    assert_tasks
    row.update!(details: row.details.merge("change" => plan.merge("round" => "earlier")))
    assert_tasks
  end

  test "paid changes keep a valid original, while a stale exit decision cannot reopen the prior request" do
    row = booked
    Change.request!(@a, row.id, version: row.lock_version, kind: "reschedule", at: @at.tomorrow)
    assert_tasks "reschedule"
    propose(Change, row.reload, @at.tomorrow)
    assert_tasks
    Change.receive!(@a, row.id, version: row.lock_version)
    travel 60.minutes
    assert_tasks "reply"
    check_link(row, "booking", "reply", "change")
    Change.expire!(row.id)
    assert_equal @at, row.reload.scheduled_at
    assert_tasks
    Change.request!(@a, row.id, version: row.lock_version, kind: "replace", reason: "家属希望换人")
    assert_tasks "replace"
    as_worker { Change.exit!(@session, row.id, **current(row.reload), reason: "请假事由") }
    assert_tasks "exit"
    check_link(row, "booking", "exit", "change")
    url = change_arrangement_admins_order_path(row, desk: "booking", issue: "exit", q: row.order_no)
    args = { version: row.reload.lock_version, operation: "reject", review_note: "核实可继续" }
    post url, params: args
    assert_response :see_other
    follow_redirect!
    assert_select "a[href=?]", admins_tasks_path(desk: "booking", issue: "exit", q: row.order_no), text: "返回共享待办"
    assert_tasks "replace"
    sign_in create_authorized_admin!(username: "another", role: "operator")
    assert_no_difference("Log.count") { post url, params: args.merge(operation: "approve") }
    assert_equal "rejected", row.reload.assignment.dig("exit", "status")
    assert_tasks "replace"
  end

  test "current visit only, late and reported absence are independent, no automatic report at the waiting deadline" do
    row = booked
    travel_to @at + 10.minutes
    exception(row)
    assert_tasks "checkin"
    check_link(row, "arrival", "checkin", "fulfillment")
    handle(row, "reject")
    assert_tasks
    confirmed(row.reload)
    assert_tasks "late"
    as_worker { Arrival.contact!(@session, row.id, **current(row), result: "unreachable") }
    travel_to @at + 40.minutes
    assert_tasks "late"
    as_worker { Arrival.report!(@session, row.id, **current(row.reload)) }
    assert_tasks "absence", "late"
    get admins_root_path
    assert_select "[data-task=arrival] strong", text: "2"
    check_link(row, "arrival", "absence", "fulfillment")
    handle(row.reload, "late", contact_result: "已与家人沟通")
    assert_tasks "absence"
    handle(row.reload, "absent")
    assert_tasks
    assert_equal "cancelled", row.reload.status
  end

  test "materials use this checklist deadline only, no records from a prior location or prior visit" do
    row = booked
    checklist(row, [ 1 ])
    travel 1.hour
    assert_tasks
    @settings.update!(settings: @settings.settings.merge("material_minutes" => 60))
    checklist(row.reload, [ 2 ])
    assert_equal "consent", row.reload.details.dig("materials", "progress")
    travel 60.minutes - 1.second
    assert_tasks
    travel 1.second
    assert_tasks "materials"
    check_link(row, "arrival", "materials", "materials")
    checklist(row.reload, [])
    assert_tasks
    exception(row.reload)
    assert_tasks "checkin"
    row.update!(details: row.details.merge("arrangement_revision" => 1))
    assert_tasks
    checklist(row, [ 1 ])
    travel 1.hour
    assert_tasks "materials"
    row.reload.update!(details: row.details.merge("location_revision" => 1))
    assert_tasks
  end

  test "missing materials and subsequent authorization share the same deadline and one task" do
    @settings.update!(settings: @settings.settings.merge("material_minutes" => 30))
    @values = @values.merge(patient_id: @same.id, patient_version: @same.lock_version)
    row = booked
    checklist(row, [ 1 ])
    assert_equal "missing", row.reload.details.dig("materials", "progress")
    travel 30.minutes
    assert_tasks "materials"
    Appointments::Materials.supply!(@a, row.id, version: row.lock_version, patient_version: @same.reload.lock_version,
      type: 1, value: "SAMPLE-1999")
    assert_equal "consent", row.reload.details.dig("materials", "progress")
    assert_tasks "materials"
    owner = Patients::OrderAccess.new(@a)
    owner.decide!(row.id, type: 1, ticket: owner.review(row.id)[:ticket], allow: true)
    assert_tasks
  end

  test "an earlier leave item still needs verification but cannot withdraw the new invitation" do
    row = platform
    invite(row)
    first = row.assignment["attempt_no"]
    no = file_leave(@at, @at + 1.hour)
    as_worker { Leave.withdraw!(@session, no: no, version: leave["version"]) }
    travel_to row.invitation_due
    Dispatch.expire!(row.id, first)
    assert_tasks "leave", "timeout"
    invite(row.reload)
    assert_tasks "leave"
    url = admins_review_leave_path("#{@taker.id}-#{no}", desk: "leave")
    args = { order_id: row.id, order_version: row.lock_version, version: leave["version"], review_note: "已核实新安排" }
    assert_no_difference("Log.count") { post url, params: args.merge(operation: "withdraw") }
    assert_tasks "leave"
    post url, params: args.merge(operation: "checked")
    assert_tasks
    assert row.reload.active_invitation?(row.assignment["attempt_no"])
    refute_equal first, row.assignment["attempt_no"]
  end

  test "leave is per item after withdrawal, no disclosure through an order-only grant or old URL" do
    first = booked
    second = booked(key: "second", at: @at.tomorrow)
    no = file_leave(@at, @at.tomorrow + 1.hour)
    as_worker { Leave.withdraw!(@session, no: no, version: leave["version"]) }
    assert_tasks "leave", "leave"
    filters = { desk: "leave", q: no, app_id: first.app_id }
    get admins_tasks_path(filters)
    assert_select "tbody tr", count: 2
    refute_includes response.body, "陪同家属"
    links = css_select("tbody a").map { |a| a["href"] }
    assert_equal [ first, second ].map { |r| "leave-order-#{r.id}" }, links.map { |href| URI(href).fragment }
    get links.first
    assert_select "#leave-order-#{first.id}", text: /#{first.order_no}/
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    url = admins_review_leave_path("#{@taker.id}-#{no}", filters)
    args = { order_id: first.id, order_version: first.reload.lock_version, version: leave["version"], operation: "keep", review_note: "保留" }
    post url, params: args
    assert_redirected_to links.first
    assert_no_difference("Log.count") { post url, params: args }
    assert_tasks "leave"
    get admins_tasks_path(filters)
    assert_equal links.last, css_select("tbody a").sole["href"]
    narrow_to(first.app_id)
    get admins_root_path
    assert_select "[data-task=leave]", count: 0
    get admins_tasks_path
    refute_includes response.body, no
    get admins_tasks_path(filters)
    assert_response :not_found
    get links.last
    assert_response :forbidden
    post url, params: args.merge(order_id: second.id, version: leave["version"], order_version: second.reload.lock_version)
    assert_response :forbidden
    assert_nil leave["items"].last["result"]
    get admins_order_path(second)
    assert_response :ok
    refute_includes response.body, "陪同家属"
  end

  test "visible sources, last page fallback and revocation use the original order grant" do
    waiting(@a, "other")
    rows = 21.times.map { |i| waiting(@b, "w#{i}", at: @at + (i / 2 + 1).days + (i.odd? ? 13 : -5).hours) }
    filters = { desk: "booking", issue: "coordinate", app_id: @apps.last.id, page: 2 }
    get admins_tasks_path(filters)
    assert_select "tbody tr", count: 1
    old = css_select("tbody a").sole["href"]
    get old
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    last = rows.last
    Coordination.unable!(@desk, last.id, version: last.lock_version)
    get admins_tasks_path(filters)
    assert_redirected_to admins_tasks_path(filters.merge(page: 1))
    follow_redirect!
    assert_select "tbody tr", count: 20
    narrow_to(@apps.first.id)
    assert_tasks "coordinate"
    get old
    assert_response :not_found
    get admins_tasks_path(filters)
    assert_response :not_found
  end

  private

  def assert_tasks(*issues)
    rows = Admins::SharedTasks.new(Admins::UserAccess.new(@desk)).list(desk: "all").to_a
    assert_equal issues.sort, rows.map(&:task_status).sort
    assert rows.all?(&:readonly?)
  end

  def check_link(row, desk, issue, section)
    before = [ row.reload.lock_version, Log.count, Fund.count ]
    filters = { desk: desk, issue: issue, q: row.order_no, app_id: row.app_id }
    get admins_tasks_path(filters)
    assert_response :ok
    assert_select "tbody tr", count: 1
    [ @patient.name, @patient.phone, @taker.phone, "请假事由", "家属希望换人", "门诊服务台", "投诉超时" ].each do |text|
      refute_includes response.body, text
    end
    url = css_select("tbody a").sole["href"]
    assert_equal section, URI(url).fragment
    get url
    assert_response :ok
    assert_select "##{section}", count: 1
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    assert_equal before, [ row.reload.lock_version, Log.count, Fund.count ]
  end

  def narrow_to(app_id)
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ app_id ]))
  end

  def waiting(session = @a, key = "waiting", at: @at + 13.hours)
    record(session, key, at: at, accept_coordination: true, service_version: @service.lock_version)
  end

  def platform
    intake = Appointments::Intake.new(@a)
    args = { key: "platform", values: @values.merge(at: @at, service_version: @service.lock_version) }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
    row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@b).cover!(row.id, ticket: ticket)
    row.reload
  end

  def invite(row)
    candidate = Dispatch.candidates(@desk, row.id, version: row.lock_version).sole
    Dispatch.invite!(@desk, row.id, version: row.lock_version, ticket: candidate.ticket)
    row.reload
  end

  def propose(flow, row, at)
    option = flow.options(@desk, row.id, version: row.lock_version, at: at).sole
    flow.propose!(@desk, row.id, version: row.lock_version, ticket: option.ticket)
    row.reload
  end

  def checklist(row, required)
    Appointments::Materials.confirm!(@desk, row.id, version: row.lock_version, required: required, to_view: required)
  end

  def file_leave(start_at, end_at)
    as_worker { Leave.file!(@session, key: "request", start_at: start_at, end_at: end_at, reason: "陪同家属") }
  end

  def leave = @taker.reload.schedule.fetch("leaves").sole
end
