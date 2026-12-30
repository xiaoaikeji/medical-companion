require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class AppointmentSchedulingTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include Devise::Test::IntegrationHelpers

  Flow = Appointments::Scheduling

  setup do
    prepare_appointments
    @desk = create_authorized_admin!(username: "timedesk", role: "customer_service")
    @operator = create_authorized_admin!(username: "timeops", role: "operator")
    sign_in @desk
  end

  test "covered original from either app can be previewed and scheduled once via the same scoped detail" do
    order = covered(person: @taker.id)
    before = order.attributes.except("updated_at", "lock_version", "scheduled_at", "details")
    counts = [ Order.count, MarketingEvent.count, PointOperation.count ]
    paths = [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ]
    paths.each do |filter|
      get admins_orders_path(filter.merge(status: "awaiting_time", app_id: order.app_id))
      assert_response :success
      assert_select "tbody tr", count: 1, text: /待补时间/
      assert_select "a[href*='status=awaiting_time']", minimum: 1
      get admins_order_path(order, filter)
      assert_select "section.card:first-of-type .card-header .badge", text: "待补时间"
    end
    context = paths.last.merge(status: "awaiting_time", page: 2, q: order.order_no, app_id: order.app_id)
    get admins_order_path(order, context.merge(slot_date: @at.to_date.iso8601, slot_time: "10:00"))
    assert_response :success
    assert_select "#schedule", text: /指定人员可接/
    assert_select "#confirm-time", text: /待通知指定人员/
    ticket = css_select("#confirm-time input[name=ticket]").first["value"]
    assert_nil order.reload.scheduled_at
    assert_nil order.details.dig("assignment", "hold")
    payload = { version: order.lock_version, ticket: ticket, taker_id: @other.id, slot_time: "09:20" }
    assert_raises(Catalog::Error) { Flow.confirm!(@operator, order.id, **payload.slice(:version, :ticket)) }
    post schedule_admins_order_path(order, context), params: payload
    assert_redirected_to admins_order_path(order, context)
    follow_redirect!
    assert_select "#schedule", count: 0
    assert_select "a[href=?]", admins_orders_path(context), text: /返回预约订单/
    assert_select "dd", text: "待通知指定人员"
    assert_equal before, order.reload.attributes.except("updated_at", "lock_version", "scheduled_at", "details")
    assert_equal @at, order.scheduled_at
    assert_equal "held", order.details.dig("assignment", "hold", "status")
    assert_equal [ order.id ], Appointments::Calendar.for(taker_ids: [ @taker.id ]).pluck(:order_id)
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ], except: order.id)
    day = { taker: @taker, service: @service, date: @at.to_date, area_id: @area.id, hospital_id: @hospital.id }
    refute TakerAvailability.for_day(**day).ranges.any? { |a, b| 600.between?(a, b) }
    assert TakerAvailability.for_day(**day, exclude_order_id: order.id).ranges.any? { |a, b| 600.between?(a, b) }
    assert_nil order.taker_id
    assert_equal counts, [ Order.count, MarketingEvent.count, PointOperation.count ]
    post schedule_admins_order_path(order, context), params: payload
    assert flash[:alert].present?
    assert_equal @at, order.reload.scheduled_at
    assert_raises(Catalog::Error) { preview(order) }
    log = Log.where(action: "appointment.time_set", target_id: order.id).sole
    assert_equal @desk.id, log.actor_id
    get admins_operation_log_path(log)
    assert_response :ok
    assert_select "dd", text: /待通知指定人员/
    assert_includes response.body, order.order_no
    refute_match(/SPECIMEN|#{@patient.phone}|#{ticket[0, 30]}/, response.body)
    get admins_orders_path(status: "awaiting_time")
    assert_select "tbody tr", count: 0
  end

  test "platform handoff does not reserve an arbitrary worker or rewrite a repriced service" do
    order = covered
    @service.update!(price: 31900)
    slot = preview(order)
    assert_nil slot.person
    assert_equal 1, slot.count
    confirm(order, slot)
    assert_equal "dispatch", order.reload.details.dig("assignment", "handoff")
    assert_equal 18800, order.item["price"]
    assert_nil order.taker_id
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    assert_equal "used", @coupon.reload.state
    assert_raises(Catalog::Error) { preview(order) }
  end

  test "a revoked operator, changed order, borrowed or tampered preview cannot save" do
    order = covered
    other = covered(key: "second", patient_id: @same.id)
    slot = preview(order)
    assert_raises(Catalog::Error) { confirm(other, slot) }
    assert_raises(Catalog::Error) { Flow.confirm!(@desk, order.id, version: order.lock_version, ticket: "tampered") }
    order.touch
    assert_raises(Catalog::Error) { confirm(order, slot) }
    slot = preview(order)
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").delete
    get admins_order_path(order)
    assert_response :forbidden
    post schedule_admins_order_path(order), params: { version: order.lock_version, ticket: slot.ticket }
    assert_response :forbidden
    assert_raises(ActiveRecord::RecordNotFound, Patients::Denied) { confirm(order, slot) }
    assert_nil order.reload.scheduled_at
    assert_nil other.reload.scheduled_at
  end

  test "travel, other apps and patient presence are rechecked before save" do
    order = covered(person: @taker.id)
    slot = preview(order)
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "14:00" } ] } } })
    record(@a, "intervening", patient_id: @same.id, at: @at + 69.minutes, requested_taker_id: @taker.id)
    assert_raises(Catalog::Error) { confirm(order, slot) }
    assert preview(order, @at - 1.minute)
    record(@a, "presence", at: @at - 1.minute, requested_taker_id: nil)
    assert_raises(Appointments::Matching::Conflict) { preview(order, @at - 1.minute) }
    assert_nil order.reload.scheduled_at
  end

  test "same-service overlap requiring buyer confirmation has no staff override" do
    @service.update!(rules: @service.rules.merge("requires_presence" => false))
    @values[:service_version] = @service.lock_version
    order = covered
    sibling = record(@a, "related")
    assert_raises(Flow::Duplicate) { preview(order) }
    get admins_order_path(order, slot_date: @at.to_date.iso8601, slot_time: "10:00")
    assert_select "#schedule a[href=?]", admins_order_path(sibling)
    assert_select "#confirm-time", count: 0
    assert_nil order.reload.scheduled_at
  end

  test "cross-day shifts need full coverage and no new leave" do
    start = @at.change(hour: 23, min: 30)
    dates = { start.to_date.iso8601 => [ { start: "23:00", end: "24:00" } ],
      start.tomorrow.to_date.iso8601 => [ { start: "00:00", end: "00:30" } ] }
    @taker.update!(profile: { schedule: { dates: dates } })
    order = covered(person: @taker.id)
    slot = preview(order, start)
    assert_equal start + 1.hour, slot.end_at
    assert_raises(Catalog::Error) { preview(order, start + 1.minute) }
    leave = { status: "approved", start_at: (start + 55.minutes).iso8601, end_at: (start + 70.minutes).iso8601 }
    @taker.update!(profile: { schedule: { dates: dates, leaves: [ leave ] } })
    assert_raises(Catalog::Error) { confirm(order, slot) }
    @taker.update!(profile: { schedule: { dates: dates } })
    confirm(order, preview(order, start))
    assert_equal start + 1.hour, Time.iso8601(order.reload.details.dig("assignment", "hold", "end_at"))
  end

  test "no booking beyond the window, before minimum lead, with insufficient location or a disabled worker" do
    order = covered(person: @taker.id)
    slot = preview(order)
    assert_raises(Catalog::Error) { preview(order, @at + 21.days) }
    @service.update!(rules: @service.rules.merge("advance_booking" => 3000))
    assert_raises(Catalog::Error) { confirm(order, slot) }
    @service.update!(rules: @service.rules.merge("advance_booking" => 0))
    @hospital.update!(enabled: false)
    assert_raises(Catalog::Error) { confirm(order, slot) }
    @hospital.update!(enabled: true)
    @taker.update!(status: 4)
    assert_raises(Catalog::Error) { confirm(order, slot) }
    assert_nil order.reload.scheduled_at
  end

  test "a typed hospital uses actual coverage and the longer travel time, without exposing free text" do
    order = covered(person: @taker.id, hospital_id: nil, hospital_name: @hospital.name)
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "14:00" } ] } } })
    record(@a, "neighbor", patient_id: @same.id, at: @at + 89.minutes, requested_taker_id: @taker.id)
    assert_raises(Appointments::Matching::Conflict) { preview(order) }
    slot = preview(order, @at - 1.minute)
    get admins_order_path(order, slot_date: @at.to_date.iso8601, slot_time: "09:59")
    assert_select "#confirm-time", text: /手填医院/
    refute_includes response.body, @hospital.name
    @area.update!(enabled: false)
    assert_raises(Catalog::Error) { confirm(order, slot) }
    assert_nil order.reload.scheduled_at
  end

  test "unpaid and closed orders are not eligible and audit failure rolls back the entire write" do
    pending = record(@a, "cash", at: nil)
    assert_raises(Catalog::Error) { preview(pending) }
    travel_to(pending.expires_at + 1.second) { Appointments::PaymentSweep.check!(pending.id) }
    assert_raises(Catalog::Error) { preview(pending.reload) }
    order = covered(person: @taker.id)
    slot = preview(order)
    failure = ->(event) { raise "rollback" if event.action == "appointment.time_set" }
    begin
      Log.set_callback(:create, :before, failure)
      assert_raises(RuntimeError) { confirm(order, slot) }
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_nil order.reload.scheduled_at
    assert_nil order.details.dig("assignment", "hold")
    assert_equal "time", order.details.dig("assignment", "handoff")
    assert_empty Log.where(action: "appointment.time_set")
  end

  test "missing or forged times never become a saved slot and origin cannot be substituted" do
    order = covered
    get admins_order_path(order, slot_date: "2026-02-30", slot_time: "24:00")
    assert_select "#schedule [role=alert]", text: /有效日期/
    assert_select "#schedule form .col-sm label.required", count: 2
    assert_select "#confirm-time", count: 0
    post schedule_admins_order_path(order), params: { version: order.lock_version, slot_time: "10:00" }
    assert flash[:alert].present?
    get admins_order_path(order, owner: @buyer.id, patient: @same.id)
    assert_response :not_found
    assert_nil order.reload.scheduled_at
  end

  test "a pending appointment checks the selected worker again even with another worker available" do
    order = covered(person: @taker.id)
    slot = preview(order)
    Taker.create!(name: "赵青", nickname: "阿青", phone: "13900000223", status: 1, user: @other, area: @area, profile: @taker.profile)
    @taker.update!(profile: @taker.profile.merge("schedule" => {}))
    assert_raises(Catalog::Error) { confirm(order, slot) }
    assert_nil order.reload.scheduled_at
    assert_equal @taker.id, order.details.dig("assignment", "requested_taker_id")
  end

  test "an order cannot be staffed by its own buyer or after the original project requirements change" do
    order = covered
    slot = preview(order)
    @taker.update!(user: @buyer)
    assert_raises(Catalog::Error) { confirm(order, slot) }
    @taker.update!(user: @worker)
    @service.update!(rules: @service.rules.merge("manual_approval_required" => true))
    assert_raises(Catalog::Error) { confirm(order, slot) }
    assert_nil order.reload.scheduled_at
  end

  private

  def covered(key: "untimed", person: nil, **changes)
    @coupon = voucher(@service.price)
    intake = Appointments::Intake.new(@b)
    args = { key: key, values: @values.merge(at: nil, requested_taker_id: person, **changes) }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: @coupon.id).ticket
    order = intake.record!(**args, ticket: ticket)
    assert_raises(Catalog::Error) { preview(order) }
    Appointments::Payment.new(@a).cover!(order.id, ticket: ticket)
  end

  def preview(order, at = @at)
    Flow.preview(@desk, order.id, version: order.lock_version, at: at)
  end

  def confirm(order, slot)
    Flow.confirm!(@desk, order.id, version: order.lock_version, ticket: slot.ticket)
  end
end
