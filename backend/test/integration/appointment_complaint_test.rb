require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class AppointmentComplaintTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService

  Cases = Appointments::Complaint
  Terms = Appointments::ComplaintRules
  Finish = Appointments::Completion
  Refund = Appointments::ServiceRefund
  Review = Appointments::ServiceRefundReview

  setup do
    @operator = create_authorized_admin!(username: "cases_operator", role: "operator")
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
  end

  test "Tuesday 10 complaint and 11 refund save four hours once until Wednesday 9, even on old deadlines and retries" do
    pending
    due = Time.zone.local(2026, 12, 15, 14)
    assert_equal due, deadline
    travel_to due - 4.hours
    claim = submit_case
    assert_equal 14400, remaining
    assert_nil deadline
    travel 1.hour
    quote = Refund.preview(@a, @row.id, requested_cents: 1000)
    number = Refund.request!(@b, @row.id, ticket: quote["ticket"], reason: "申请核对原款")["refund_no"]
    travel 1.hour
    closed = withdraw(claim)
    assert_equal "withdrawn", closed["status"]
    assert_equal 14400, remaining
    assert_equal [ "refund" ], @row.fulfillment["completion_blocks"]
    travel_to due
    assert_equal :blocked, Finish.recheck!(@row.id, automatic: true)
    travel_to due.tomorrow.change(hour: 9)
    args = { number: number, decision: "reject" }
    ticket = Review.preview(@desk, @row.id, **args).ticket
    Review.decide!(@desk, @row.id, ticket: ticket, **args, note: "核实服务符合约定")
    assert_equal due.tomorrow.change(hour: 13), deadline
    assert_nil remaining
    travel 1.hour
    assert_no_difference("Log.count") { withdraw(claim) }
    assert_equal due.tomorrow.change(hour: 13), deadline
    assert_equal :waiting, Finish.recheck!(@row.id, automatic: true)
    travel_to deadline
    assert_equal :completed, Finish.recheck!(@row.id, automatic: true)
    assert_no_difference("Fund.count") { Finish.recheck!(@row.id, automatic: true) }
    assert_equal 1, @row.reload.fulfillment["completion_events"].count { |e| e["action"] == "auto_completed" }
  end

  test "first reply and next steps use separate submission snapshots, no synthetic close or remark in results" do
    @row = booked
    reviews = Setting.create!(key: "reviews", settings: { submit_days: 20 })
    first = submit_case
    assert_match BusinessNumber::FORMAT, first["no"]
    assert_equal 24.hours.from_now, Time.iso8601(first["respond_by"])
    assert_equal 72.hours.from_now, Time.iso8601(first["resolve_by"])
    rules = { "respond_hours" => "3", "resolve_hours" => "7" }
    token = Terms.version(reviews)
    assert_raises(Patients::Denied) { Terms.save!(@desk, token, rules) }
    Terms.save!(@operator, token, rules)
    assert_equal 20, reviews.reload.settings["submit_days"]
    assert_raises(Catalog::Error) { Terms.save!(@operator, token, rules) }
    assert_raises(Catalog::Error) { Terms.save!(@operator, Terms.version(reviews), rules.merge("respond_hours" => "0")) }
    second = submit_case("second")
    assert_equal 3.hours.from_now, Time.iso8601(second["respond_by"])
    assert_equal 7.hours.from_now, Time.iso8601(second["resolve_by"])
    travel 4.hours
    assert task(second).overdue?(:response)
    refute task(first).overdue?(:response)
    handle_case(second, "reply")
    assert_raises(Catalog::Error) { handle_case(second, "close") }
    updated = current_case(second)
    assert updated["first_reply_at"]
    assert_nil updated["feedback_at"]
    assert_raises(Catalog::Error) { handle_case(updated, "progress", next_step: "") }
    travel 3.hours
    assert task(second).overdue?(:feedback)
    handle_case(updated, "progress")
    updated = current_case(second)
    assert_equal "processing", updated["status"]
    assert_equal "明天再次联系", updated["updates"].last["next_step"]
    refute task(second).overdue?(:feedback)
    refute updated.to_json.include?("核对排班记录")
    handle_case(updated, "close")
    assert_raises(Catalog::Error) { withdraw(updated) }
    assert_equal "closed", current_case(second)["status"]
    assert_equal first["respond_by"], current_case(first)["respond_by"]
    assert_equal "pending", current_case(first)["status"]
  end

  test "only verified buyer and in-scope handlers can access case-bound encrypted evidence" do
    @row = booked
    [ @session, @c, @desk, @buyer ].each do |stranger|
      assert_raises(Patients::Denied) { submit_case(session: stranger) }
      assert_raises(Patients::Denied) { Cases.history(stranger, @row.id) }
    end
    assert_raises(MediaUpload::Invalid) { submit_case(photos: [ fixture_file_upload("storage.png", "image/jpeg") ]) }
    claim = submit_case(photos: [ image ])
    assert_no_difference("Log.count") { assert_equal claim, submit_case(session: @b, version: 0) }
    second = submit_case("second", photos: [ image ])
    args = { no: claim["no"], attachment_id: claim["attachment_ids"].sole }
    type, body = Cases.photo(@b, @row.id, **args)
    assert_equal "image/jpeg", type
    refute_equal body, @row.reload.complaint_photos.first.blob.download
    assert_equal [ type, body ], Cases.staff_photo(@desk, @row.id, **args, download: true)
    assert_raises(Patients::Denied) { Cases.photo(@c, @row.id, **args) }
    assert_raises(Patients::Denied) { Cases.photo(@b, @row.id, **args.merge(no: second["no"])) }
    assert_raises(Patients::Denied) { Cases.staff_photo(@desk, @row.id, **args.merge(no: second["no"])) }
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { Cases.staff_photo(@desk, @row.id, **args) }
    assert_raises(Patients::Denied) { handle_case(claim, "close") }
    @buyer.update!(status: "disabled")
    assert_raises(Patients::Denied) { Cases.photo(@a, @row.id, **args) }
    assert_raises(Patients::Denied) { withdraw(claim) }
    assert_not_includes @row.reload.details.to_json, "希望核对到场时间"
    audit = Log.where("action LIKE 'appointment.complaint_%'").pluck(:details).to_json
    %w[希望核对到场时间 attachment_ids cover.jpg].each { |s| assert_not_includes audit, s }
  end

  test "audit rollback protects attachments and the clock, independent risks survive withdrawal" do
    pending
    old = deadline
    fail_audit("submitted") { submit_case(photos: [ image ]) }
    assert_empty @row.reload.complaint_photos
    assert_equal old, deadline
    assert_empty Cases.history(@a, @row.id)
    first = submit_case
    second = submit_case("second")
    fail_audit("close") { handle_case(first, "close") }
    fail_audit("withdrawn") { withdraw(first) }
    assert_equal "pending", current_case(first)["status"]
    withdraw(first)
    assert_nil deadline
    @row.update!(details: @row.details.merge("risks" => { "independent" => { "status" => "pending" } }))
    handle_case(second, "close")
    assert_nil deadline
    assert_equal [ "risks" ], @row.fulfillment["completion_blocks"]
    assert_equal :blocked, Finish.recheck!(@row.id, automatic: true)
  end

  test "one actual segment pauses, only explicit recheck permits settlement once on original due date" do
    pending(extra: true)
    Finish.confirm!(@a, @row.id, version: version)
    original = @segment.reload.details.dig("commission", "settle_at")
    assert_raises(Patients::Denied) { submit_case(row_ids: [ @segment.id + 100 ]) }
    claim = submit_case(row_ids: [ @segment.id ])
    assert_equal "paused", @segment.reload.details.dig("commission", "status")
    assert_equal "pending", @row.reload.details.dig("commission", "status")
    travel_to Time.iso8601(original) + 1.minute
    assert_equal :paid, Appointments::CommissionSettlement.call(@row.id)
    assert_equal :paused, Appointments::CommissionSettlement.call(@segment.id)
    assert_raises(Catalog::Error) { retain }
    handle_case(claim, "close")
    sign_in @desk
    event = Log.find_by!(action: "appointment.complaint_close")
    get admins_order_path(@row, complaint_log: event.id)
    assert_response :ok
    assert_select "#complaint-#{claim['no']}", text: /加时第 1 段 · #{@segment.order_no}/
    assert_equal "completed", @row.reload.status
    assert_nil deadline
    assert_equal :paused, Appointments::CommissionSettlement.call(@segment.id)
    assert_equal original, @segment.reload.details.dig("commission", "settle_at")
    retain
    assert_difference("Fund.count", 1) { 2.times { assert_equal :paid, Appointments::CommissionSettlement.call(@segment.id) } }
    assert_equal 5000, Fund.find_by!(order: @segment).amount
    assert_no_difference("Fund.count") { withdraw(submit_case("after", row_ids: [ @row.id, @segment.id ])) }
  end

  test "a title-only withdrawal event is padded so its timeline icon stays separate" do
    @row = booked
    claim = submit_case
    withdraw(claim)
    sign_in @desk
    get admins_order_path(@row)
    events = "#complaint-#{claim['no']} .timeline-event-card"
    assert_select "#{events}.py-2", count: 1, text: /下单人撤销/
    assert_select "#{events}:not(.py-2)", count: 1, text: /下单人提交/
  end
  test "overdue notices distinguish the first reply from an update on the complaint" do
    @row = booked
    claim = submit_case
    sign_in @desk
    section = "#complaint-#{claim['no']}"
    travel 72.hours
    get admins_order_path(@row)
    assert_select section, text: /首次回应超时、反馈超时，请尽快告知用户处理进展或结果/

    handle_case(claim, "reply")
    get admins_order_path(@row)
    %w[对外回复 内部依据].each { |label| assert_select "#{section} .timeline dt", text: label }
    get admins_orders_path(complaint: "response")
    assert_select "tbody tr", count: 0
    get admins_orders_path(complaint: "feedback")
    assert_select "nav[aria-label='投诉跟进'] a.active", text: "反馈超时"
    assert_select "tbody tr", count: 1
    get admins_order_path(@row)
    assert_select "#{section} .text-danger span", text: "反馈超时，请尽快告知用户处理进展或结果"

    handle_case(current_case(claim), "progress")
    get admins_order_path(@row)
    assert_select "#{section} .text-danger", count: 0
    get admins_orders_path(complaint: "open")
    assert_select "tbody tr", count: 1
  end

  test "handler filters and returns to this family, restricted materials and operation links recheck access" do
    @row = booked
    claim = submit_case(photos: [ image ])
    sign_in @desk
    context = { complaint: "response", owner: @buyer.id, patient: @patient.id, q: claim["no"], app_id: @apps.first.id }
    get admins_orders_path(context)
    assert_response :ok
    assert_select "tbody tr", count: 0
    travel 24.hours
    get admins_orders_path(context)
    assert_select "tbody tr", count: 1
    assert_select "a[href=?]", admins_order_path(@row, context.merge(anchor: "complaint-#{claim['no']}")), text: "详情"
    assert_select "nav[aria-label='投诉跟进'] a.active", text: "首次回应超时"
    assert_not_includes response.body, "希望核对到场时间"
    get admins_order_path(@row, context)
    assert_response :ok
    assert_select "a[href=?]", admins_orders_path(context), text: "返回预约订单"
    assert_select "#complaint-#{claim['no']}", text: /首次回应超时，请尽快回复用户/
    assert_select ".page-header a.btn[aria-label='返回预约订单'] .d-sm-inline", text: "预约订单"
    assert_select "#complaint-#{claim['no']} > .card-header .btn:not(.btn-sm)", count: 3
    photo = complaint_photo_admins_order_path(@row)
    proof = { no: claim["no"], attachment_id: claim["attachment_ids"].first, mode: "view" }
    post photo, params: proof
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "image/jpeg", response.media_type
    post photo, params: proof.merge(no: "000000000000")
    assert_response :not_found
    path = complaint_review_admins_order_path(@row, context)
    data = { no: claim["no"], version: 1, order_version: version, step: "progress", checked: "1",
      reply: "已受理本次投诉", internal_note: "内部核对派单记录" }
    post path, params: { complaint_review: data }
    assert_response :unprocessable_content
    assert_select "#case-#{claim['no']}-progress[data-reopen]"
    assert_select "textarea", text: data[:reply]
    data[:next_step] = "核对后再次联系"
    post path, params: { complaint_review: data }
    assert_redirected_to admins_order_path(@row, context.merge(anchor: "complaint-#{claim['no']}"))
    event = Log.find_by!(action: "appointment.complaint_progress")
    get admins_operation_log_path(event)
    assert_response :ok
    assert_includes response.body, claim["no"]
    assert_select "a[href*=?]", "complaint_log=#{event.id}"
    [ data[:reply], data[:internal_note], data[:next_step] ].each do |secret|
      assert_not_includes response.body, secret
      assert_not_includes event.details.to_json, secret
      assert_not_includes @row.reload.details.to_json, secret
    end
    assert_no_difference("Log.where(action: 'appointment.complaint_progress').count") do
      post path, params: { complaint_review: data }
    end
    assert_response :see_other
    get admins_orders_path(context)
    assert_select "tbody tr", count: 0
    get admins_orders_path(context.merge(complaint: "open"))
    assert_select "tbody tr", count: 1
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.last.id ]))
    post photo, params: proof.merge(mode: "download")
    assert_response :not_found
    get admins_order_path(@row, complaint_log: event.id)
    assert_response :not_found
    post path, params: { complaint_review: data }
    assert_response :not_found
    get admins_operation_log_path(event)
    assert_response :not_found
    get admins_complaint_settings_path
    assert_response :forbidden
  end

  test "hours have separate management access, version, audit and no impact on unrelated keys" do
    args = { respond_hours: "8", resolve_hours: "36", revision: Terms.version(nil), submit_days: "1" }
    sign_in @desk
    patch admins_complaint_settings_path, params: { complaint_rules: args }
    assert_response :forbidden
    sign_in @operator
    get admins_complaint_settings_path
    assert_response :ok
    patch admins_complaint_settings_path, params: { complaint_rules: args }
    assert_redirected_to admins_complaint_settings_path
    assert_equal({ "respond_hours" => 8, "resolve_hours" => 36 }, Setting.find_by!(key: "reviews").settings)
    get admins_operation_log_path(Log.find_by!(action: Terms::ACTION))
    assert_response :ok
    assert_includes response.body, "首次回应 8 小时"
    patch admins_complaint_settings_path, params: { complaint_rules: args.merge(respond_hours: "9") }
    assert_response :unprocessable_content
  end

  test "same-day collision retries on a different order and preserves immutable complaint evidence" do
    @row = booked
    previous = submit_case
    first = @row
    @row = booked(key: "another", at: @at.tomorrow)
    generate = BusinessNumber.method(:generate)
    values = [ previous["no"], generate.call ]
    BusinessNumber.define_singleton_method(:generate) { |_| values.shift }
    other = submit_case
    refute_equal previous["no"], other["no"]
    assert_equal 2, Log.where(action: "appointment.complaint_submitted").count
    assert_raises(Patients::Denied) { withdraw(previous) }
    assert_not first.reload.update(details: first.details.except("complaints"))
    handle_case(other, "close")
    assert_not @row.reload.update(details: @row.details.except("complaints"))
  ensure
    BusinessNumber.define_singleton_method(:generate, generate) if generate
  end

  test "a cancelled service stays closed, a complaint is never an automatic refund or debit" do
    @row = booked
    @row = Appointments::Cancellation.request!(@a, @row.id, version: version, reason: "time")
    status = @row.reload.refund_status
    assert_no_difference("Fund.count") do
      claim = submit_case
      withdraw(claim)
    end
    assert_equal "cancelled", @row.reload.status
    assert_equal status, @row.refund_status
    assert_nil deadline
  end

  private

  def pending(extra: false)
    serving(cash: true)
    if extra
      @segment = settle(reserve, setup: false)
      travel_to @segment.scheduled_at
      enter(@segment)
      travel 1.hour
      finish(@segment)
    else
      travel_to @at + 5.hours
    end
    as_worker { Finish.submit!(@session, @row.id, **current(@row.reload)) }
  end

  def retain
    Appointments::CommissionReview.call(@desk, @row.id, version: version, row_id: @segment.id,
      row_version: @segment.reload.lock_version, decision: "retain", amount: "", reason: "已核对履约无责", checked: "1")
  end

  def deadline = @row.reload.fulfillment["completion_due_at"]&.then { |s| Time.iso8601(s) }
  def remaining = @row.reload.fulfillment["completion_remaining_seconds"]
  def image = fixture_file_upload("cover.jpg", "image/jpeg")
  def current_case(claim) = Cases.history(@b, @row.id).find { |r| r["no"] == claim["no"] }
  def task(claim) = Appointments::ComplaintCase.find!(@row.reload, claim["no"])

  def submit_case(key = "first", session: @a, **args)
    Cases.request!(session, @row.id, **{ version: version, key: key, type: "服务过程", description: "希望核对到场时间" }.merge(args))
  end

  def withdraw(claim)
    Cases.withdraw!(@b, @row.id, no: claim["no"], order_version: version, version: claim["version"])
  end

  def handle_case(claim, step, **args)
    Cases.handle!(@desk, @row.id, no: claim["no"], order_version: version, version: claim["version"], step: step,
      **{ checked: "1", reply: "已核对服务安排", internal_note: "核对排班记录", refund_no: nil,
        next_step: ("明天再次联系" if step == "progress") }.merge(args))
  end

  def fail_audit(action)
    callback = ->(log) { raise "audit" if log.action == "appointment.complaint_#{action}" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { yield }
  ensure
    Log.skip_callback(:create, :before, callback)
  end
end
