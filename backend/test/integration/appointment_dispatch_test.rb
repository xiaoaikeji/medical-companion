require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class AppointmentDispatchTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include Devise::Test::IntegrationHelpers

  Flow = Appointments::Dispatch

  setup do
    prepare_appointments
    @desk = create_authorized_admin!(username: "dispatchdesk", role: "customer_service")
    @operator = create_authorized_admin!(username: "dispatchops", role: "operator")
    @session = appointment_session(@apps.first, @worker)
    sign_in @desk
  end

  test "dispatch on the original scoped order rechecks the chosen candidate and withdraws one round only" do
    order = covered
    context = { owner: @buyer.id, patient: @patient.id, app_id: @apps.last.id, page: 2, status: "dispatch" }
    get admins_orders_path(context.except(:page))
    assert_select "tbody tr", count: 1, text: /待派单/
    get admins_order_path(order, context.merge(candidates: 1))
    assert_response :ok
    assert_select "#dispatch", text: /暂无评价/
    assert_select "#dispatch", text: /暂无数据/
    assert_select "head script[src*='tom-select.base']", count: 1
    assert_select "#invite-person select[data-enhanced-select=search]"
    ticket = css_select("#invite-person option").last["value"]
    assert_nil order.reload.taker_id
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    payload = { operation: "invite", version: order.lock_version, ticket: ticket, taker_id: @other.id }
    assert_raises(Catalog::Error) { Flow.invite!(@operator, order.id, version: order.lock_version, ticket: ticket) }
    post invitation_admins_order_path(order, context), params: payload
    assert_redirected_to admins_order_path(order, context.merge(anchor: "dispatch"))
    follow_redirect!
    assert_select "#dispatch .card-header .badge", text: "待接单"
    assert_select "dd", text: "已保留，待接单"
    assert_select "head script[src*='tom-select.base']", count: 1
    assert_select "#dispatch dd", text: /#{@taker.nickname} · ##{@taker.id}/ do
      assert_select "button.btn-sm[data-bs-target='#withdraw-invitation'] svg"
    end
    assert_select "#dispatch dt", text: "通知状态"
    assert_select "#dispatch dd", text: /待通知/ do
      assert_select "button[aria-label='查看通知说明']"
      assert_select "button[data-bs-target='#withdraw-invitation']", count: 0
    end
    assert_select "#withdraw-invitation select[data-enhanced-select=single]"
    assert_select "#invite-person", count: 0
    assert_select "a[href=?]", admins_orders_path(context)
    assert_equal @taker.id, order.reload.taker_id
    assert_equal "manual", order.assignment["kind"]
    assert_nil order.assignment["requested_taker_id"]
    first = order.assignment.fetch("attempt_no")
    assert_match BusinessNumber::FORMAT, first
    post invitation_admins_order_path(order, context), params: payload
    assert flash[:alert]
    assert_equal 1, Log.where(action: "appointment.invited").count
    assert_equal :invited, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
    get admins_orders_path(status: "invited")
    assert_select "tbody tr", count: 1, text: /待接单/
    post invitation_admins_order_path(order, context), params: { operation: "withdraw", version: order.lock_version,
      attempt: first, reason: "mistake" }
    follow_redirect!
    assert_select "#dispatch details li", count: 2
    assert_select "#dispatch", text: /邀请有误/
    assert_select "dd", text: "已释放"
    assert_nil order.reload.taker_id
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    invite(order)
    assert_not_equal first, order.reload.assignment["attempt_no"]
    assert_raises(Catalog::Error) { withdraw(order, first) }
    Flow.expire!(order.id, first)
    assert_equal @taker.id, order.reload.taker_id
    event = Log.find_by!(action: "appointment.withdrawn")
    get admins_operation_log_path(event)
    assert_response :ok
    assert_select "dd", text: first
    assert_includes response.body, "邀请有误"
    refute_includes response.body, @patient.phone
  end

  test "direct conversion keeps one interval and one held card unit without granting document access" do
    card = pass_card
    order = covered(person: @taker.id, card: card)
    before = order.attributes.slice("payment", "checkout", "paid", "snapshot", "user_id", "patient_id", "app_id")
    assert_equal :held, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
    assert_raises(Catalog::Error) { choices(order) }
    2.times { AppointmentDispatchWorker.new.perform(order.id) }
    assert_equal before, order.reload.attributes.slice(*before.keys)
    assert_equal @taker.id, order.taker_id
    assert_equal @taker.id, order.assignment["requested_taker_id"]
    assert_equal "converted", order.assignment.dig("hold", "status")
    assert_equal "converted", Appointments::Reservation.sync!(order.id)
    assert_equal :invited, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
    assert_equal 1, Log.where(action: "appointment.invited").count
    assert_nil card.reload.activated_at
    assert_equal "held", card.pass_entries.sole.state
    assert_not Appointments::PatientOrders.new.lock_current!(order.id).eligible
    withdraw(order)
    assert_equal "review", order.reload.assignment["handoff"]
    assert_equal @taker.id, order.assignment["requested_taker_id"]
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    assert_raises(Catalog::Error) { choices(order) }
    assert_equal "held", card.pass_entries.sole.state
    get admins_orders_path(status: "review")
    assert_select "tbody tr", text: /待客服核实/
  end

  test "the real time supplement enqueues only a new original handoff; scans ignore legacy orders" do
    order = covered(person: @taker.id, at: nil)
    get admins_orders_path(status: "awaiting_time")
    assert_select "td.marketing-status", text: "待补时间"
    get admins_orders_path(status: "pending_confirmation")
    assert_select "tbody tr", count: 0
    AppointmentDispatchWorker.new.perform
    assert_nil order.reload.taker_id
    flow = Appointments::Scheduling
    slot = flow.preview(@desk, order.id, version: order.lock_version, at: @at)
    flow.confirm!(@desk, order.id, version: order.lock_version, ticket: slot.ticket)
    assert order.reload.assignment["direct_pending"]
    get admins_orders_path(status: "pending_confirmation")
    assert_select "td.marketing-status", text: "待确认"
    2.times { AppointmentDispatchWorker.new.perform }
    assert order.reload.invited?(order.assignment["attempt_no"])
    other = covered(person: @taker.id, key: "old", at: nil)
    other.update!(details: other.details.merge("assignment" => other.assignment.merge("handoff" => "notify")), scheduled_at: @at)
    get admins_order_path(other)
    assert_select "#dispatch", text: /原安排待核实/
    AppointmentDispatchWorker.new.perform
    assert_nil other.reload.taker_id
  end

  test "time starts at issue, not payment, and timeout jobs never revoke a later round" do
    order = covered
    travel_to(5.minutes.from_now) do
      invite(order)
      first = order.reload.assignment["attempt_no"]
      assert_equal 15.minutes.from_now, order.invitation_due
      @settings.update!(settings: @settings.settings.merge("accept_minutes" => 21))
      assert_equal 15.minutes.from_now, order.reload.invitation_due
      Flow.expire!(order.id, first)
      assert_equal @taker.id, order.reload.taker_id
      get admins_order_path(order)
      assert_select "#change form"
    end
    travel_to(order.invitation_due) do
      first = order.assignment["attempt_no"]
      assert_not order.active_invitation?(first)
      get admins_order_path(order)
      assert_select "#dispatch .card-header .badge.bg-danger-lt", text: "接单超时"
      assert_select "#change", count: 0
      assert_select "#withdraw-invitation, [data-bs-target='#withdraw-invitation'], [aria-label='查看通知说明']", count: 0
      assert_raises(Catalog::Error) { withdraw(order) }
      assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
      get admins_orders_path(status: "invited")
      assert_select "tbody tr", count: 0
      get admins_orders_path(status: "expired")
      assert_select "td.marketing-status", text: "接单超时"
      get admins_orders_path(status: "pending_confirmation")
      assert_select "tbody tr", count: 0
      2.times { AppointmentDispatchWorker.new.perform(order.id, first) }
      assert_equal 1, Log.where(action: "appointment.timed_out").count
      assert_equal "timeout", order.reload.assignment["reason"]
      assert_nil order.taker_id
      invite(order)
      assert_equal 21.minutes.from_now, order.reload.invitation_due
      Flow.expire!(order.id, first)
      assert_equal "invited", order.reload.assignment["status"]
      assert_not_equal first, order.assignment["attempt_no"]
    end
  end

  test "direct failure keeps the original, and an accepted or cancelled round cannot be timed out" do
    order = covered(person: @taker.id)
    hold = order.assignment.fetch("hold")
    @taker.update!(status: 4)
    Flow.direct!(order.id)
    assert_equal "review", order.reload.assignment["handoff"]
    assert_equal "covered", order.payment_status
    assert_nil order.taker_id
    assert_equal @taker.id, order.assignment["requested_taker_id"]
    assert_equal hold, order.assignment["hold"]
    assert_raises(Marketing::Pending) { Appointments::Reservation.sync!(order.id) }
    assert_raises(Catalog::Error) { choices(order) }
    @taker.update!(status: 1)
    AppointmentDispatchWorker.new.perform
    assert_nil order.reload.taker_id
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "15:00" } ] } } })
    other = covered(key: "platform", at: @at + 90.minutes)
    invite(other)
    attempt = other.reload.assignment["attempt_no"]
    original = other.details
    travel_to(other.invitation_due + 1.minute) do
      other.update!(details: original.merge("assignment" => original["assignment"].merge("status" => "accepted")))
      Flow.expire!(other.id, attempt)
      assert_equal "accepted", other.reload.assignment["status"]
      other.update!(details: original, status: "cancelled")
      Flow.expire!(other.id, attempt)
      assert_equal @taker.id, other.reload.taker_id
      assert_empty Log.where(action: "appointment.timed_out")
    end
  end

  test "latest cross-app commitments and qualifications win over a stale candidate list" do
    order = covered
    ticket = choices(order).sole.ticket
    @taker.update!(profile: @taker.profile.merge("schedule" => {}))
    assert_raises(Catalog::Error) { invite(order, ticket) }
    assert_empty choices(order)
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "12:00" } ] } } })
    record(@c, "competing", patient_id: @foreign.id, requested_taker_id: @taker.id)
    assert_raises(Catalog::Error) { invite(order, ticket) }
    assert_nil order.reload.taker_id
    assert_equal 1, Appointments::Calendar.for(taker_ids: [ @taker.id ]).size
  end

  test "expired access, revoked staff, wrong patient and tampered inputs are refused" do
    order = covered
    ticket = choices(order).sole.ticket
    assert_raises(Catalog::Error) { invite(order, "forged") }
    post invitation_admins_order_path(order, owner: @buyer.id, patient: @same.id),
      params: { operation: "invite", version: order.lock_version, ticket: ticket }
    assert_response :not_found
    sign_in @desk
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").delete
    get admins_order_path(order, candidates: 1)
    assert_response :forbidden
    post invitation_admins_order_path(order), params: { operation: "invite", version: order.lock_version, ticket: ticket }
    assert_response :forbidden
    assert_raises(ActiveRecord::RecordNotFound, Patients::Denied) { invite(order, ticket) }
    assert_nil order.reload.taker_id
  end

  test "revoking order access prevents viewing or withdrawing an active invitation" do
    order = covered
    invite(order)
    attempt = order.reload.assignment.fetch("attempt_no")
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").delete
    get admins_order_path(order)
    assert_response :forbidden
    assert_select "#withdraw-invitation, [data-bs-target='#withdraw-invitation']", count: 0
    post invitation_admins_order_path(order), params: { operation: "withdraw", version: order.lock_version,
      attempt: attempt, reason: "verify" }
    assert_response :forbidden
    assert order.reload.active_invitation?(attempt)
  end

  test "a different current person, a new time limit or wrong selection never reuses old permission" do
    order = covered
    prior = choices(order).sole.ticket
    @settings.update!(settings: @settings.settings.merge("accept_minutes" => 7))
    assert_raises(Catalog::Error) { invite(order, prior) }
    invite(order)
    target = Taker.create!(name: "刘晴", nickname: "阿晴", phone: "13900000266", status: 1, user: @other, area: @area, profile: @taker.profile)
    order.reload.update!(taker: target)
    attempt = order.assignment["attempt_no"]
    assert_raises(Catalog::Error) { withdraw(order) }
    travel_to(order.invitation_due + 1.second) { Flow.expire!(order.id, attempt) }
    assert_equal target.id, order.reload.taker_id
    assert_empty Log.where(action: "appointment.timed_out")
  end

  test "system-issued events show their true source and stay inside authorized logs" do
    order = covered(person: @taker.id)
    Flow.direct!(order.id)
    log = Log.where(action: "appointment.invited").sole
    get admins_operation_log_path(log)
    assert_response :not_found
    root = create_authorized_admin!(username: "dispatchlog")
    sign_in root
    get admins_operation_logs_path(operation: "appointment.invited")
    assert_response :success
    assert_select "tbody tr", count: 1, text: /系统/
    get admins_operation_log_path(log)
    assert_response :success
    assert_select "dd", text: "系统"
    assert_select "dd", text: "系统自动处理"
    assert_select "dd", text: order.reload.assignment["attempt_no"]
    refute_includes response.body, @taker.phone
  end

  test "an expired card prevents a direct invitation without losing the original settlement" do
    card = pass_card
    order = covered(person: @taker.id, card: card)
    card.update!(activate_by: @at - 1.minute)
    Flow.direct!(order.id)
    assert_equal "review", order.reload.assignment["handoff"]
    assert_nil order.taker_id
    assert_equal "covered", order.payment_status
    assert_equal "held", card.pass_entries.sole.state
    assert_empty Log.where(action: "appointment.invited")
  end

  test "event failure rolls back invitation and release independently of the original settlement" do
    order = covered(person: @taker.id)
    fail_log("appointment.invited") { Flow.direct!(order.id) }
    assert_equal "covered", order.reload.payment_status
    assert_equal "held", order.assignment.dig("hold", "status")
    assert_nil order.taker_id
    Flow.direct!(order.id)
    fail_log("appointment.withdrawn") { withdraw(order.reload) }
    assert_equal "invited", order.reload.assignment["status"]
    assert_equal @taker.id, order.taker_id
    assert_empty Log.where(action: "appointment.withdrawn")
  end

  test "a logged-in worker still needs a verified role, exact active round and account for a limited projection" do
    reader = Class.new(Appointments::InvitationAccess) do
      def self.current_worker?(_identity, _person) = true
    end
    order = covered(person: @taker.id)
    assert_raises(Patients::Denied) { reader.read(@session, id: order.id, attempt: nil) }
    Flow.direct!(order.id)
    attempt = order.reload.assignment["attempt_no"]
    assert_raises(Patients::Denied) { Appointments::InvitationAccess.read(@session, id: order.id, attempt: attempt) }
    assert_raises(Patients::Denied) { reader.read(@b, id: order.id, attempt: attempt) }
    assert_raises(Patients::Denied) { reader.read(@session, id: order.id, attempt: "other") }
    summary = reader.read(@session, id: order.id, attempt: attempt)
    assert_equal "王＊＊", summary[:patient]
    assert_equal @hospital.name, summary[:hospital]
    assert_empty summary.keys & %i[contact address price payable payment documents emergency_contact]
    @taker.update!(status: 3)
    assert_raises(Patients::Denied) { reader.read(@session, id: order.id, attempt: attempt) }
    @taker.update!(status: 1)
    withdraw(order)
    assert_raises(Patients::Denied) { reader.read(@session, id: order.id, attempt: attempt) }
  end

  test "notice retries use one event per recipient and do not notify a previous round" do
    local = Class.new(Appointments::InvitationNotice) do
      def self.verified_target(_order, recipient)
        { channel_type: "wecom_group", channel_key: "isolated-#{recipient.join('-')}" }
      end
    end
    order = covered
    invite(order)
    event = Log.find_by!(action: "appointment.invited")
    assert_equal :pending, Appointments::InvitationNotice.publish(event.id)
    assert_nil local.publish(event.id, true)
    Setting.create!(key: "notifications", settings: { events: { local::REMINDER => { lead_minutes: 3 } } })
    assert_nil local.publish(event.id, true)
    2.times { local.publish(event.id) }
    assert_equal "pending", Notification.where(subject: order).sole.status
    travel_to(order.reload.invitation_due - 2.minutes) do
      2.times { local.publish(event.id, true) }
      assert_equal 1, Notification.where(subject: order, event: local::REMINDER).size
    end
    @taker.update!(status: 3)
    assert_nil local.publish(event.id)
    @taker.update!(status: 1)
    travel_to(order.reload.invitation_due + 1.second) do
      assert_nil local.publish(event.id, true)
      assert_nil local.publish(event.id)
      2.times { AppointmentDispatchWorker.new.perform }
      expired = Log.where(action: "appointment.timed_out").sole
      2.times { local.publish(expired.id) }
      assert_equal 1, Notification.where(subject: order, event: "appointment.timed_out").size
      invite(order.reload)
      assert_nil local.publish(expired.id)
      assert_nil local.publish(event.id)
    end
  end

  test "a settled platform appointment can still query and invite inside the new booking cut-off" do
    set_lead_time
    order = covered
    travel_to(@at - 119.minutes)
    assert_raises(ServiceBooking::Unavailable) { Appointments::Matching.for_order(order, @at - 30.minutes) }
    assert_raises(ServiceBooking::Unavailable) { Appointments::Matching.for_order(order, @at - 30.minutes, dispatch: true) }
    assert_raises(ServiceBooking::Unavailable) do
      ServiceBooking.check!(service: @service, at: @at, hospital_id: @hospital.id, dispatch_order: order.attributes)
    end
    get admins_order_path(order, candidates: 1)
    assert_response :ok
    assert_select "#invite-person"
    invite(order)
    assert_equal @taker.id, order.reload.taker_id
    assert_equal @at, order.scheduled_at
    assert_equal "invited", order.assignment["status"]
  end

  test "delayed direct work converts the same hold after the lead-time cut-off" do
    set_lead_time
    order = covered(person: @taker.id)
    hold = order.assignment.fetch("hold")
    travel_to(@at - 119.minutes)
    2.times { AppointmentDispatchWorker.new.perform(order.id) }
    assert_equal @taker.id, order.reload.taker_id
    assert_equal hold.merge("status" => "converted"), order.assignment["hold"]
    assert_equal :invited, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
    assert_equal 1, Log.where(action: "appointment.invited").count
    assert_empty Log.where(action: "appointment.dispatch_review")
  end

  test "a timed out platform invitation can be offered to a different person at the original time" do
    set_lead_time
    order = covered
    invite(order)
    first = order.reload.assignment.fetch("attempt_no")
    travel_to(order.invitation_due + 1.second)
    Flow.expire!(order.id, first)
    alternate = Taker.create!(name: "林静", nickname: "小静", phone: "13900000291", status: 1, user: @other, area: @area, profile: @taker.profile)
    ticket = choices(order.reload).find { |choice| choice.id == alternate.id }.ticket
    invite(order, ticket)
    assert_equal alternate.id, order.reload.taker_id
    assert_not_equal first, order.assignment.fetch("attempt_no")
    assert_equal @at, order.scheduled_at
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
  end

  test "shortening the horizon affects new bookings and first scheduling but not a settled original" do
    future = @at + 7.days
    order = covered(at: future)
    untimed = covered(at: nil, key: "untimed")
    @settings.update!(settings: @settings.settings.merge("max_days" => 2))
    assert_raises(ServiceBooking::Unavailable) { record(@c, "new", at: future, patient_id: @foreign.id) }
    assert_raises(ServiceBooking::Unavailable) do
      Appointments::Scheduling.preview(@desk, untimed.id, version: untimed.lock_version, at: future)
    end
    invite(order)
    assert_equal future, order.reload.scheduled_at
    assert_equal @taker.id, order.taker_id
  end

  test "new requests, settlement and choosing another time still enforce lead time" do
    set_lead_time
    intake = Appointments::Intake.new(@b)
    args = { key: "awaiting", values: @values }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
    order = intake.record!(**args, ticket: ticket)
    travel_to(@at - 119.minutes)
    assert_raises(ServiceBooking::Unavailable) { record(@c, "new", patient_id: @foreign.id) }
    assert_raises(ServiceBooking::Unavailable) { Appointments::Payment.new(@a).cover!(order.id, ticket: ticket) }
    assert_equal "pending_settlement", order.reload.status
    assert_raises(Catalog::Error) { choices(order) }
    assert_raises(ServiceBooking::Unavailable) { Appointments::Matching.for_order(order, @at, dispatch: true) }
  end

  test "inside the lead time dispatch still checks location, leave and the actual start" do
    set_lead_time
    order = covered
    ticket = choices(order).sole.ticket
    travel_to(@at - 119.minutes)
    @hospital.update!(enabled: false)
    assert_raises(ServiceBooking::Unavailable) { invite(order, ticket) }
    @hospital.update!(enabled: true)
    profile = @taker.profile
    leave = { status: "approved", start_at: @at.iso8601, end_at: (@at + 1.hour).iso8601 }
    @taker.update!(profile: profile.merge("schedule" => profile.fetch("schedule").merge("leaves" => [ leave ])))
    assert_raises(Appointments::Matching::Conflict) { invite(order, ticket) }
    @taker.update!(profile: profile)
    travel_to(@at)
    assert_raises(Flow::Review) { invite(order, ticket) }
    assert_nil order.reload.taker_id
    assert_empty Log.where(action: "appointment.invited")
  end

  private

  def set_lead_time
    travel_to(@at - 121.minutes)
    @service.update!(rules: @service.rules.merge("advance_booking" => 120))
    @values[:service_version] = @service.lock_version
  end

  def covered(person: nil, key: "original", at: @at, card: nil)
    intake = Appointments::Intake.new(@b)
    args = { key: key, values: @values.merge(at: at, requested_taker_id: person) }
    selection = card ? { choice: "card", card_id: card.id, bucket: "office" } : { choice: "coupon", coupon_id: voucher(@service.price).id }
    ticket = intake.preview(**args, **selection).ticket
    row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@a).cover!(row.id, ticket: ticket)
  end

  def choices(order)
    Flow.candidates(@desk, order.id, version: order.lock_version)
  end

  def invite(order, ticket = choices(order).sole.ticket)
    Flow.invite!(@desk, order.id, version: order.lock_version, ticket: ticket)
  end

  def withdraw(order, attempt = order.assignment["attempt_no"])
    Flow.withdraw!(@desk, order.id, version: order.lock_version, attempt: attempt, reason: "verify")
  end

  def fail_log(action)
    failure = ->(event) { raise "rollback" if event.action == action }
    Log.set_callback(:create, :before, failure)
    assert_raises(RuntimeError) { yield }
  ensure
    Log.skip_callback(:create, :before, failure)
  end
end
