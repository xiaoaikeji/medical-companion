require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_worker"

class AppointmentChangesTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentWorker
  include Devise::Test::IntegrationHelpers

  Flow = Appointments::Dispatch
  Access = Appointments::InvitationAccess
  Materials = Appointments::Materials

  setup do
    prepare_appointments
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    @taker.update!(profile: { schedule: { weekly: (1..7).index_with { [ { start: "08:00", end: "21:00" } ] } } })
    @desk = create_authorized_admin!(username: "materialsdesk", role: "customer_service")
    sign_in @desk
    @session = appointment_session(@apps.last, @worker)
    @reader = Patients::OrderAccess.new(@session)
    @owner = Patients::OrderAccess.new(@b)
  end

  Change = Appointments::Change
  Leave = Appointments::Leave

  test "a second order taking Tuesday between proposal and agreement preserves Monday and every benefit" do
    row = accepted
    at = @at + 1.day
    answer = offer(row, at)
    issued(at: at, key: "later", patient: @same)
    assert_raises(Catalog::Error) { agree(row, answer) }
    assert_equal @at, row.reload.scheduled_at
    assert_equal "accepted", row.assignment["status"]
    assert_equal [ @at, at ], Appointments::Calendar.for(taker_ids: [ @taker.id ]).pluck(:start_at)
    assert_equal 1, MarketingEvent.where(kind: "checkout", number: row.order_no, action: "settle").count
  end

  test "same person reschedule keeps the original paid order, invalidates prior proof and declines replays" do
    row = accepted
    row.update!(details: row.details.merge("verification_code" => "sample", "checkin" => true))
    prior = round(row)
    answer = offer(row, @at + 1.day)
    assert_raises(Patients::Denied) { Change.respond!(@c, row.id, version: answer[:version], decision: :agree) }
    agree(row, answer)
    assert_equal @at + 1.day, row.reload.scheduled_at
    assert_not row.details.key?("checkin")
    assert_not row.details.key?("verification_code")
    assert_equal prior[:attempt], row.assignment["attempt_no"]
    assert_equal "accepted", row.assignment["status"]
    assert_raises(Catalog::Error) { agree(row, answer) }
    assert_equal @at + 1.day, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:start_at]
  end

  test "card expiry and booking window are checked when the time changes" do
    card = pass_card(deadline: @at + 1.hour)
    row = issued(card: card)
    assert_raises(Catalog::Error) { Change.options(@desk, row.id, version: row.lock_version, at: @at + 1.day) }
    @settings.update!(settings: @settings.settings.merge("max_days" => 1))
    assert_equal @at, row.reload.scheduled_at
    assert_equal "held", card.pass_entries.find_by!(kind: "use").state
    assert_equal "invited", row.assignment["status"]
  end

  test "cancellation withdraws the current grant and a stale material link cannot read the order" do
    row = accepted
    checklist(row, [ 1 ], [ 1 ])
    grant(row.reload, 1)
    old = round(row.reload)
    assert_equal [ 1 ], row.details.dig("materials", "authorized_documents")
    Appointments::Cancellation.request!(@a, row.id, version: row.lock_version, reason: "unneeded")
    assert_empty row.reload.details.dig("materials", "authorized_documents")
    assert_nil row.details.dig("materials", "assignment")
    assert_empty row.details.dig("materials", "revisions")
    as_worker do
      assert_raises(Patients::Denied) { Access.assigned(@session, id: row.id, attempt: old[:attempt]) }
      assert_raises(Patients::Denied, Patients::Conflict) { @reader.read!(row.id, type: 1, **old) }
    end
  end

  test "a confirmed replacement must start from a new round with no inherited access" do
    row = accepted
    checklist(row, [ 1 ], [ 1 ])
    grant(row.reload, 1)
    row.reload
    old = round(row)
    another
    @service.update!(rules: @service.rules.merge("advance_booking" => 2880))
    Change.request!(@a, row.id, version: row.lock_version, kind: "replace", reason: "希望安排其他人员")
    answer = propose(row.reload, @at)
    assert_equal @taker.id, row.reload.taker_id
    assert_equal [ 1 ], row.details.dig("materials", "authorized_documents")
    agree(row, answer)
    assert_equal @replacement.id, row.reload.taker_id
    assert_equal @taker.id, row.assignment["requested_taker_id"]
    refute_equal old[:attempt], row.assignment["attempt_no"]
    assert_equal [], row.details.dig("materials", "authorized_documents")
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    as_worker do
      assert_raises(Patients::Denied) { Access.assigned(@session, id: row.id, attempt: old[:attempt]) }
      assert_raises(Patients::Denied) { Flow.respond!(@session, id: row.id, **old, answer: :accept) }
    end
    Flow.expire!(row.id, old[:attempt])
    assert_nil Appointments::InvitationNotice.publish(Log.find_by!(action: "appointment.change_proposed").id)
    as_worker(@other) do
      attempt = row.assignment["attempt_no"]
      refute Access.read(@c, id: row.id, attempt: attempt).key?(:contact)
      Flow.respond!(@c, id: row.id, **round(row), answer: :accept)
      assert_equal "consent", row.reload.details.dig("materials", "progress")
    end
  end

  test "exit requires the current accepted worker and approval, a rejected exit keeps access" do
    row = accepted
    request = -> { Change.exit!(@session, row.id, **round(row), reason: "临时有事") }
    assert_raises(Patients::Denied, &request)
    as_worker(&request)
    assert_equal "accepted", row.reload.assignment["status"]
    Change.resolve!(@desk, row.id, version: row.lock_version, operation: "reject", note: "已协调继续")
    assert_equal "rejected", row.reload.assignment.dig("exit", "status")
    result = as_worker { Change.exit_result(@session, id: row.id, attempt: row.assignment["attempt_no"]) }
    assert_equal({ "status" => "rejected", "opinion" => "已协调继续" }, result)
    assert_equal @taker.id, row.taker_id
    as_worker(&request)
    approve = -> { Change.resolve!(@desk, row.id, version: row.lock_version, operation: "approve", note: "已核实") }
    row.reload
    fail_audit("appointment.exit_approved", &approve)
    assert_equal @taker.id, row.reload.taker_id
    approve.call
    assert_raises(Catalog::Error, &approve)
    assert_nil row.reload.taker_id
    assert_equal "review", row.assignment["handoff"]
    assert_not Flow.manual?(row)
    Change.resolve!(@desk, row.id, version: row.lock_version, operation: "refund", origin: "worker", note: "无法履约")
    assert_equal "cancelled", row.reload.status
    assert_equal 0, row.refunded
    assert_equal "refund", row.details.dig("change", "state")
  end

  test "a cross-day leave preserves two decisions on withdrawal and separately tracks the third" do
    one = issued
    two = accepted(at: @at + 2.hours, key: "two")
    three = accepted(at: @at + 4.hours, key: "three")
    args = { key: "request", start_at: @at - 11.hours, end_at: @at + 5.hours, reason: "陪家人出行" }
    assert_raises(Patients::Denied) { Leave.file!(@session, **args) }
    as_worker do
      assert_raises(Catalog::Error) { Leave.file!(@session, **args.merge(reason: "")) }
      assert_empty Leave.preview(@session, start_at: @at + 5.hours, end_at: @at + 6.hours)
      @no = Leave.file!(@session, **args)
      assert_equal @no, Leave.file!(@session, **args)
      assert_equal 3, Leave.mine(@session).sole["pending_orders"]
      assert_equal :pending, Appointments::InvitationNotice.publish(Log.where(action: "taker.leave_requested").sole.id)
    end
    assert_equal [ one.id, two.id, three.id ], leave["items"].pluck("id")
    assert_empty Appointments::Matching.for_order(one, @at + 1.hour).people
    assert_equal @taker.id, Appointments::Matching.for_order(one, @at + 6.hours).people.sole.id
    fail_audit("taker.leave_item") { process_item(one, "withdraw") }
    assert_equal "invited", one.reload.assignment["status"]
    process_item(one, "withdraw")
    process_item(two, "approve")
    assert_raises(Catalog::Error) { process_item(two.reload, "approve") }
    as_worker { Leave.withdraw!(@session, no: @no, version: leave["version"]) }
    assert_equal [ "withdraw", "approve", nil ], leave["items"].pluck("result")
    assert_nil one.reload.taker_id
    assert_nil two.reload.taker_id
    assert_equal @taker.id, three.reload.taker_id
    assert_equal @taker.id, Appointments::Matching.for_order(one, @at).people.sole.id
    process_item(three, "keep")
    assert_equal "withdrawn", leave["status"]
    assert_nil Appointments::InvitationNotice.publish(Log.where(action: "taker.leave_requested").sole.id)
    refute_includes Log.all.pluck(:details).to_json, args[:reason]
  end

  test "service in progress allows only documented manual handover" do
    row = accepted
    row.update!(status: "in_service", details: row.details.merge("fulfillment" => { "started_at" => @at.iso8601 }))
    assert_raises(Catalog::Error) { Change.request!(@b, row.id, version: row.lock_version, kind: "replace", reason: "换人") }
    as_worker { @no = Leave.file!(@session, key: "x", start_at: @at, end_at: @at + 1.hour, reason: "有事") }
    assert_raises(Catalog::Error) { process_item(row, "approve") }
    process_item(row, "handover")
    assert_equal "in_service", row.reload.status
    assert_equal @taker.id, row.taker_id
    assert_equal "manual", row.assignment.dig("handover", "status")
    assert_equal @no, row.assignment.dig("handover", "leave_no")
    revision = row.lock_version
    Change.resolve!(@desk, row.id, version: revision, operation: "handover", note: "补充交接时段")
    assert_equal @no, row.reload.assignment.dig("handover", "leave_no")
    assert_equal "补充交接时段", row.assignment.dig("handover", "opinion")
    records = row.details.fetch("arrangement_history").select { |item| item["action"] == "handover" }
    assert_equal [ "已核实", "补充交接时段" ], records.map { |item| item.dig("handover", "opinion") }
    assert_equal @no, records.first.dig("handover", "leave_no")
    assert_raises(Catalog::Error) { Change.resolve!(@desk, row.id, version: revision, operation: "handover", note: "原页重交") }
    assert_equal @no, row.reload.assignment.dig("handover", "leave_no")
    assert_equal [ "in_service", @taker.id ], [ row.status, row.taker_id ]
  end

  test "manual handover only links leave after its own review" do
    row = accepted
    row.update!(status: "in_service", details: row.details.merge("fulfillment" => { "started_at" => @at.iso8601 }))
    as_worker { @no = Leave.file!(@session, key: "x", start_at: @at, end_at: @at + 1.hour, reason: "有事") }
    Change.resolve!(@desk, row.id, version: row.reload.lock_version, operation: "handover", note: "交接登记")
    assert_nil row.reload.assignment.dig("handover", "leave_no")
    process_item(row, "handover")
    assert_equal @no, row.reload.assignment.dig("handover", "leave_no")
    records = row.details.fetch("arrangement_history").select { |item| item["action"] == "handover" }
    assert_equal [ nil, @no ], records.map { |item| item.dig("handover", "leave_no") }
    assert_equal [ "in_service", @taker.id ], [ row.status, row.taker_id ]
  end

  test "replacing a worker rechecks the proposed account, card expiry, leave and eligibility before release" do
    card = pass_card(deadline: @at + 5.days)
    row = accepted(card: card)
    another
    Change.request!(@b, row.id, version: row.lock_version, kind: "replace", reason: "更换人员")
    answer = propose(row.reload, @at + 1.day)
    card.update!(activate_by: @at + 1.day)
    assert_raises(Catalog::Error) { agree(row, answer) }
    card.update!(activate_by: @at + 2.days)
    @replacement.update!(status: 4)
    assert_raises(Catalog::Error) { agree(row, answer) }
    @replacement.update!(status: 1)
    as_worker(@other) do
      no = Leave.file!(@c, key: "urgent", start_at: @at + 1.day, end_at: @at + 2.days, reason: "临时有事")
      assert_raises(Catalog::Error) { agree(row, answer) }
      Leave.withdraw!(@c, no: no, version: Leave.mine(@c).sole.fetch("version"))
    end
    assert_equal @taker.id, row.reload.taker_id
    fail_audit("appointment.invited") { agree(row, answer) }
    assert_equal @taker.id, row.reload.taker_id
    agree(row, answer)
    assert_equal @replacement.id, row.reload.taker_id
    assert_equal [ "held" ], card.pass_entries.where(kind: "use").pluck(:state)
    assert_equal "covered", row.payment_status
    assert_equal 1, Log.where(action: "appointment.change_applied").count
  end

  test "a review without confirmed loss does not cancel a settled order" do
    row = issued
    withdraw(row)
    answer = propose(row.reload, @at + 1.day)
    Change.respond!(@b, row.id, version: answer[:version], decision: :decline_all)
    assert_equal "pending_confirmation", row.reload.status
    assert_equal "review", row.details.dig("change", "state")
    assert_equal "none", row.refund_status
  end

  test "an expired answer and an audit failure leave the initial slot intact" do
    row = accepted
    answer = offer(row, @at + 1.day)
    fail_audit("appointment.change_applied") { agree(row, answer) }
    assert_equal @at, row.reload.scheduled_at
    assert_equal "received", row.details.dig("change", "state")
    travel_to(answer[:due] + 1.second) do
      assert_raises(Catalog::Error) { agree(row, answer) }
      2.times { Change.follow_up! }
      assert_equal "kept", row.reload.details.dig("change", "state")
      assert_equal 1, Log.where(action: "appointment.change_expired").count
      assert_equal @taker.id, row.taker_id
    end
    row.update!(payment: row.payment.merge("issue" => "invalid"))
    assert_raises(Catalog::Error) { Change.options(@desk, row.id, version: row.lock_version, at: @at + 2.days) }
  end

  test "an invitation withdrawn after proposing cannot be revived with the old buyer answer" do
    row = issued
    answer = offer(row, @at + 1.day)
    withdraw(row.reload)
    assert_equal "review", row.reload.details.dig("change", "state")
    assert_raises(Catalog::Error) { agree(row, answer) }
    assert_raises(Catalog::Error) { Change.receive!(@a, row.id, version: row.reload.lock_version) }
    assert_equal "review", row.assignment["handoff"]
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
  end

  test "the owner declining two alternatives after an approved exit preserves payment and a full refund task" do
    row = accepted
    as_worker { Change.exit!(@session, row.id, **round(row), reason: "临时有事") }
    Change.resolve!(@desk, row.id, version: row.reload.lock_version, operation: "approve", note: "属实")
    answer = propose(row.reload, @at + 1.day)
    Change.respond!(@b, row.id, version: answer[:version], decision: :decline_all)
    assert_equal "cancelled", row.reload.status
    assert_equal "covered", row.payment_status
    assert_equal 0, row.refunded
    assert_not Flow.manual?(row)
    get admins_orders_path(follow_up: "refund")
    assert_select "td.order-progress", text: "待核实全退"
    get admins_order_path(row)
    assert_select "#change", text: /待核实全额退款/
    refute_includes response.body, "无退款"
  end

  test "the desk can propose on the original detail only and loses write access on revocation" do
    row = accepted
    at = @at + 1.day
    Change.request!(@a, row.id, version: row.lock_version, kind: "reschedule", at: at)
    context = { owner: @buyer.id, patient: @patient.id, follow_up: "change", page: 2 }
    get admins_order_path(row, context.merge(change_date: at.to_date.iso8601, change_time: "10:00"))
    assert_response :success
    assert_select "a[href=?]", admins_orders_path(context)
    assert_select "#offer-change select[data-enhanced-select]"
    assert_select "#change form .col-sm label.required", count: 2
    assert_select "#offer-change .modal-dialog-scrollable"
    form = { operation: "propose", version: row.reload.lock_version, ticket: css_select("#offer-change option").last["value"] }
    post change_arrangement_admins_order_path(row, context), params: form
    assert_redirected_to admins_order_path(row, context.merge(anchor: "change"))
    follow_redirect!
    assert_select "#change", text: /待下单人查看/
    assert_equal @at, row.reload.scheduled_at
    post change_arrangement_admins_order_path(row, context), params: form
    assert flash[:alert]
    event = Log.where(action: "appointment.change_proposed").sole
    get admins_operation_log_path(event)
    assert_response :success
    assert_select "a[href=?]", admins_order_path(row, anchor: "change")
    post change_arrangement_admins_order_path(row, context), params: form.merge(operation: "agree", version: row.lock_version)
    assert flash[:alert]
    post change_arrangement_admins_order_path(row, context.merge(patient: @same.id)), params: form
    assert_response :not_found
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").delete
    post change_arrangement_admins_order_path(row, context), params: form
    assert_response :forbidden
    assert_equal "proposed", row.reload.details.dig("change", "state")
  end

  test "leave without overlapping orders keeps actions together and fills only the empty list" do
    as_worker { @no = Leave.file!(@session, key: "clear", start_at: @at, end_at: @at + 1.hour, reason: "家人复诊") }
    get admins_leave_path("#{@taker.id}-#{@no}")
    assert_response :ok
    assert_select ".card-header .d-flex button.btn:not(.btn-sm)[data-bs-toggle=modal]", count: 2
    assert_select "section.card.flex-fill .empty-title", text: "请假时段没有重叠预约"
    assert_select "button[aria-controls=leave-history][aria-expanded=false]"
    assert_select "#leave-history.collapse .timeline-event", count: 1
  end

  test "leave list puts the person ID first and dates after the review columns for repeated requests" do
    ranges = [ [ @at, @at + 1.hour ], [ @at + 2.hours, @at + 3.hours ] ]
    numbers = as_worker do
      ranges.map.with_index { |(from, to), index| Leave.file!(@session, key: "list-#{index}", start_at: from, end_at: to, reason: "家事") }
    end
    get admins_leaves_path(taker_id: @taker.id)
    assert_response :ok
    assert_select "table.table-mobile-xl", count: 1
    columns = [ "人员 ID", "请假编号", "服务人员", "审核状态", "关联订单", "请假开始", "请假结束" ]
    assert_equal columns + [ "操作" ], css_select("thead th").map { |cell| cell.text.strip }
    rows = css_select("tbody tr").index_by { |row| row.css("td")[1].text.strip }
    assert_equal numbers.sort, rows.keys.sort
    numbers.zip(ranges).each do |number, range|
      cells = rows.fetch(number).css("td")
      assert_equal columns + [ nil ], cells.map { |cell| cell["data-label"] }
      assert_equal [ "##{@taker.id}", number, @taker.nickname, "待审核", "无重叠", *range.map { |time| time.strftime("%Y-%m-%d %H:%M") } ],
        cells.first(7).map { |cell| cell.text.strip }
      assert_equal admins_leave_path("#{@taker.id}-#{number}", taker_id: @taker.id), cells.last.at_css("a")["href"]
    end
  end

  test "leave detail is scoped, stale review cannot undo a withdrawal, and notes stay out of logs" do
    row = issued
    as_worker { @no = Leave.file!(@session, key: "pending", start_at: @at, end_at: @at + 1.hour, reason: "陪家人去看病") }
    id = "#{@taker.id}-#{@no}"
    get admins_leaves_path(progress: "orders", q: @no, page: 999)
    assert_select "input[type=search][name=q][value=?][placeholder=?]", @no, "请假编号 / 对外昵称"
    assert_select "a[href=?]", admins_leave_path(id, progress: "orders", q: @no)
    get admins_leaves_path(q: @taker.nickname, taker_id: @taker.id)
    assert_select "tbody tr", count: 1
    get admins_leaves_path(q: "%", taker_id: @taker.id)
    assert_select "section.card.flex-fill .empty.flex-fill"
    assert_select "a[href=?]", admins_leaves_path(taker_id: @taker.id), text: "重置筛选"
    assert_select "table, .pagination", count: 0
    get admins_leaves_path(progress: "orders")
    assert_response :success
    assert_select "a[href=?]", admins_leave_path(id, progress: "orders")
    refute_includes response.body, "陪家人去看病"
    get admins_leave_path(id)
    assert_response :success
    assert_includes response.body, "陪家人去看病"
    assert_select "section.card.flex-fill, [data-bs-target='#leave-approved']", count: 0
    assert_select "[data-bs-target='#leave-rejected']"
    form = { version: leave["version"], order_id: row.id, operation: "withdraw", order_version: row.lock_version, review_note: "已联系本人" }
    post admins_review_leave_path(id), params: form
    assert_redirected_to admins_leave_path(id)
    assert_nil row.reload.taker_id
    post admins_review_leave_path(id), params: form
    assert flash[:alert]
    assert_equal 1, Log.where(action: "appointment.withdrawn").count
    event = Log.where(action: "taker.leave_item").sole
    get admins_operation_log_path(event)
    assert_response :success
    assert_select "a[href=?]", admins_leave_path(id)
    refute_includes response.body, "陪家人去看病"
    refute_includes response.body, "已联系本人"
    post admins_review_leave_path(id), params: { version: leave["version"], operation: "approved", review_note: "已处理" }
    assert_equal "approved", leave["status"]
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").delete
    get admins_leave_path(id)
    assert_response :forbidden
    post admins_review_leave_path(id), params: form
    assert_response :forbidden
    get admins_operation_log_path(event)
    assert_response :not_found
  end

  test "an ended or rejected request unblocks only otherwise free time" do
    row = issued
    as_worker { @no = Leave.file!(@session, key: "absence", start_at: @at + 2.hours, end_at: @at + 3.hours, reason: "家事") }
    assert_empty Appointments::Matching.for_order(row, @at + 2.hours).people
    travel_to(@at + 3.hours) { assert_equal "ended", Leave.status(leave) }
    Leave.review!(@desk, person_id: @taker.id, no: @no, version: leave["version"], operation: "rejected", note: "本人已更改计划")
    assert_equal @taker.id, Appointments::Matching.for_order(row, @at + 2.hours).people.sole.id
    assert_equal "invited", row.reload.assignment["status"]
    assert_raises(Patients::Denied) { Leave.withdraw!(@desk, no: @no, version: leave["version"]) }
  end

  test "a pending exit result cannot be read by another worker and a desk cannot impersonate the customer" do
    row = accepted
    another
    as_worker { Change.exit!(@session, row.id, **round(row), reason: "请假") }
    as_worker(@other) do
      assert_raises(Patients::Denied) { Change.exit_result(@c, id: row.id, attempt: row.assignment["attempt_no"]) }
    end
    assert_raises(Patients::Denied) { Change.request!(@desk, row.id, version: row.lock_version, kind: "replace", reason: "换人") }
    assert_raises(Catalog::Error) { Change.options(@desk, row.id, version: row.reload.lock_version, at: @at) }
    assert_equal @taker.id, row.reload.taker_id
    assert_equal "pending", row.assignment.dig("exit", "status")
  end

  test "a stale quote after the worker account changes cannot be saved" do
    row = accepted
    another
    @service.update!(rules: @service.rules.merge("advance_booking" => 4320))
    assert_raises(Catalog::Error) { Change.options(@desk, row.id, version: row.lock_version, at: @at + 1.day) }
    choice = Change.options(@desk, row.id, version: row.lock_version, at: @at).sole
    @replacement.update!(user: User.create!(platform: "wechat", nickname: "小林"))
    assert_raises(Catalog::Error) { Change.propose!(@desk, row.id, version: row.lock_version, ticket: choice.ticket) }
    assert_equal @taker.id, row.reload.taker_id
  end

  test "repeating the current handover from the order is a no-op only for the same staff and opinion" do
    row = accepted
    row.update!(status: "in_service", details: row.details.merge("fulfillment" => { "started_at" => @at.iso8601 }))
    as_worker { @no = Leave.file!(@session, key: "x", start_at: @at, end_at: @at + 1.hour, reason: "有事") }
    stale = row.lock_version
    process_item(row, "handover")
    snapshot = row.reload.attributes
    form = { operation: "handover", review_note: "  已核实  ", version: row.lock_version }
    post change_arrangement_admins_order_path(row), params: form
    assert_response :see_other
    assert_match(/已登记.*未重复/, flash[:notice])
    assert_equal snapshot, row.reload.attributes
    assert_equal @no, row.assignment.dig("handover", "leave_no")
    assert_equal "handover", leave["items"].sole["result"]
    assert_equal 1, Log.where(action: "appointment.handover", target_id: row.id).count
    post change_arrangement_admins_order_path(row), params: form.merge(version: stale)
    assert flash[:alert]
    assert_equal snapshot, row.reload.attributes

    other = create_authorized_admin!(username: "handoverdesk", role: "customer_service")
    [ "已核实", "家属已到院", "已核实" ].each do |text|
      Change.resolve!(other, row.id, version: row.reload.lock_version, operation: "handover", note: text)
    end
    entries = row.reload.details.fetch("arrangement_history").select { |item| item["action"] == "handover" }
    assert_equal [ @desk.id, other.id, other.id, other.id ], entries.pluck("actor_id")
    assert_equal [ "已核实", "已核实", "家属已到院", "已核实" ], entries.map { |item| item.dig("handover", "opinion") }
    assert_equal [ @no ], entries.map { |item| item.dig("handover", "leave_no") }.uniq
    assert_equal 4, Log.where(action: "appointment.handover", target_id: row.id).count
    sign_in other
    Setting.find_by!(key: "admin_user_access:#{other.id}").destroy!
    last = row.attributes
    post change_arrangement_admins_order_path(row), params: form.merge(version: row.lock_version)
    assert_response :forbidden
    assert_equal last, row.reload.attributes
  end

  test "a matching leave review links the existing order handover without rewriting its original history" do
    row = accepted
    row.update!(status: "in_service", details: row.details.merge("fulfillment" => { "started_at" => @at.iso8601 }))
    as_worker { @no = Leave.file!(@session, key: "x", start_at: @at, end_at: @at + 1.hour, reason: "有事") }
    Change.resolve!(@desk, row.id, version: row.lock_version, operation: "handover", note: "已核实")
    original = row.reload.attributes
    original_leave = leave
    fail_audit = ->(entry) { raise "audit" if entry.action == "taker.leave_item" }
    begin
      Log.set_callback(:create, :before, fail_audit)
      assert_raises(RuntimeError) { process_item(row, "handover") }
    ensure
      Log.skip_callback(:create, :before, fail_audit)
    end
    assert_equal original, row.reload.attributes
    assert_equal original_leave, leave
    process_item(row, "handover")
    assert_equal @no, row.reload.assignment.dig("handover", "leave_no")
    assert_equal "handover", leave["items"].sole["result"]
    assert_equal original.dig("details", "arrangement_history"), row.details["arrangement_history"]
    assert_equal 1, Log.where(action: "taker.leave_item").count
    assert_equal 1, Log.where(action: "appointment.handover", target_id: row.id).count
    current = row.attributes
    Change.resolve!(@desk, row.id, version: row.lock_version, operation: "handover", note: "已核实")
    assert_equal current, row.reload.attributes
    assert_raises(Catalog::Error) { process_item(row, "handover") }
    assert_equal [ "in_service", @taker.id ], [ row.reload.status, row.taker_id ]
  end

  private

  def accepted(**opts)
    row = issued(**opts)
    as_worker { respond(row) }
    row.reload
  end

  def another
    @replacement = Taker.create!(area: @area, user: @other, name: "韩宁", nickname: "小韩", status: 1,
      phone: "13000000999", profile: @taker.profile)
  end

  def offer(row, at)
    Change.request!(@b, row.id, version: row.lock_version, kind: "reschedule", at: at)
    propose(row.reload, at)
  end

  def propose(row, at)
    option = Change.options(@desk, row.id, version: row.lock_version, at: at).sole
    Change.propose!(@desk, row.id, version: row.lock_version, ticket: option.ticket)
    Change.receive!(@a, row.id, version: row.reload.lock_version)
  end

  def agree(row, answer) = Change.respond!(@b, row.id, version: answer[:version], decision: :agree)
  def leave = @taker.reload.schedule.fetch("leaves").sole
  def process_item(row, action)
    Leave.review!(@desk, person_id: @taker.id, no: @no, version: leave["version"], operation: action,
      order_id: row.id, order_version: row.lock_version, note: "已核实")
  end

  def fail_audit(action)
    failure = ->(log) { raise "audit" if log.action == action }
    Log.set_callback(:create, :before, failure)
    error = assert_raises(RuntimeError) { yield }
    assert_equal "audit", error.message
  ensure
    Log.skip_callback(:create, :before, failure)
  end

  def issued(patient: @patient, at: @at, key: "original", manual: false, card: nil)
    intake = Appointments::Intake.new(@a)
    args = { key: key, values: @values.merge(at: at, requested_taker_id: (manual ? nil : @taker.id),
      patient_id: patient.id, patient_version: patient.lock_version) }
    choice = card ? { choice: "card", card_id: card.id, bucket: "office" } : { choice: "coupon", coupon_id: voucher(@service.price).id }
    ticket = intake.preview(**args, **choice).ticket
    row = intake.record!(**args, ticket: ticket)
    row = Appointments::Payment.new(@b).cover!(row.id, ticket: ticket)
    manual ? invite(row) : Flow.direct!(row.id)
    row.reload
  end

  def round(row) = { attempt: row.assignment["attempt_no"], version: row.lock_version }

  def respond(row, answer = :accept, reason = nil)
    Flow.respond!(@session, id: row.id, **round(row), answer: answer, reason: reason)
  end

  def grant(row, type, allow = true)
    @owner.decide!(row.id, type: type, ticket: @owner.review(row.id)[:ticket], allow: allow)
  end

  def invite(row)
    option = Flow.candidates(@desk, row.id, version: row.lock_version).sole
    Flow.invite!(@desk, row.id, version: row.lock_version, ticket: option.ticket)
  end

  def withdraw(row)
    Flow.withdraw!(@desk, row.id, version: row.lock_version, attempt: row.assignment["attempt_no"], reason: "verify")
  end

  def checklist(row, required, to_view = [])
    Materials.confirm!(@desk, row.id, version: row.lock_version, required: required, to_view: to_view)
  end
end
