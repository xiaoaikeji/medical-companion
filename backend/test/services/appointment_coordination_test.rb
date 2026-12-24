require "test_helper"
require_relative "../support/appointment_setup"

class AppointmentCoordinationTest < ActiveSupport::TestCase
  include AppointmentSetup
  Flow = Appointments::Coordination

  setup do
    prepare_appointments
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 45))
    @desk = create_authorized_admin!(username: "coordinator", role: "customer_service")
    @row = record(@a, "initial", at: @at + 4.hours, accept_coordination: true)
  end

  def options(at = @at)
    Flow.options(@desk, @row.id, version: @row.reload.lock_version, at: at)
  end

  def propose(at = @at)
    ticket = options(at).first.ticket
    @row = Flow.propose!(@desk, @row.id, version: @row.lock_version, ticket: ticket)
  end

  def receive
    Flow.receive!(@b, @row.id, version: @row.reload.lock_version)
  end

  def reply(offer, decision)
    Flow.respond!(@a, @row.id, version: offer.version, decision: decision)
  end

  test "bound offer, verified receipt across apps and a choice never opens payment or allocates staff" do
    original = @row.snapshot
    @service.update!(price: 21999)
    propose
    assert_equal "proposed", @row.coordination["state"]
    assert_nil Flow.deadline(@row)
    assert_raises(Patients::Denied) { Flow.receive!(@c, @row.id, version: @row.lock_version) }
    assert_raises(Patients::Denied) { Flow.respond!(@desk, @row.id, version: @row.lock_version, decision: :agree) }
    assert_raises(Flow::Stale) { Flow.respond!(@a, @row.id, version: @row.lock_version, decision: :agree) }
    info = receive
    assert_equal [ @taker.id, @at, 18800, 0, nil ], [ info.taker_id, info.start_at, info.price, info.difference, info.amount_due ]
    assert_in_delta 45.minutes, info.reply_due_at - Time.current, 2
    assert_equal info, receive
    assert_raises(Patients::Denied) { Flow.respond!(@c, @row.id, version: info.version, decision: :agree) }
    reply(info, :agree)
    assert_raises(Flow::Stale) { reply(info, :agree) }
    assert_equal "agreed", @row.reload.coordination["state"]
    assert_equal [ "coordinating", "unpaid", nil, nil ], [ @row.status, @row.payment_status, @row.amount_due, @row.taker_id ]
    assert_nil Flow.deadline(@row)
    assert_equal original, @row.snapshot
    assert_equal @at + 4.hours, @row.scheduled_at
    assert_nil @row.details.dig("assignment", "hold")
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    assert_raises(Flow::Stale) { Flow.unable!(@desk, @row.id, version: @row.lock_version) }
    refute_match(/SPECIMEN|TEST-ONLY|130000|郑小秋|王明华/, Log.where(category: "appointment").pluck(:details).inspect)
  end

  test "replacement invalidates the previous response and expiry, changing staff eligibility blocks agreement" do
    propose
    old = receive
    propose(@at + 1.hour)
    assert_raises(Flow::Stale) { reply(old, :agree) }
    travel 46.minutes do
      Flow.expire!(@row.id, version: old.version)
      AppointmentReplyExpiryWorker.new.perform
      assert_equal "proposed", @row.reload.coordination["state"]
    end
    current = receive
    @taker.update!(profile: @taker.profile.merge("schedule" => {}))
    assert_raises(Appointments::Matching::Conflict) { reply(current, :agree) }
    reply(current, :reselect)
    assert_equal "reselect", @row.reload.coordination["state"]
    Flow.unable!(@desk, @row.id, version: @row.lock_version)
    assert_equal [ "cancelled", "closed" ], @row.reload.values_at(:status, :payment_status)
  end

  test "deadline uses the earlier start, denies a late answer, rechecks current state and closes once" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 5000))
    propose
    offer = receive
    assert_equal @at, offer.reply_due_at
    travel_to @at do
      assert_raises(Flow::Stale) { reply(offer, :agree) }
      2.times { AppointmentReplyExpiryWorker.new.perform }
    end
    assert_equal "expired", @row.reload.coordination["state"]
    assert_equal "closed", @row.payment_status
    assert_equal 1, Log.where(action: "appointment.expired").count
  end

  test "user can cancel or refuse but neither staff nor timeout can cancel a paid order" do
    propose
    reply(receive, :decline)
    assert_equal "declined", @row.reload.coordination["state"]
    @row = record(@a, "next", at: @at + 4.hours, accept_coordination: true)
    Flow.respond!(@b, @row.id, version: @row.lock_version, decision: :cancel, reason: "time")
    assert_equal "cancelled", @row.reload.status
    @row = record(@b, "third", at: @at + 4.hours, accept_coordination: true)
    propose
    info = receive
    @row.reload.update!(status: "pending_confirmation", payment_status: "paid", paid: 18800, payable: 18800,
      priced: true, paid_at: Time.current)
    travel_to(info.reply_due_at) do
      AppointmentReplyExpiryWorker.new.perform
      assert_raises(Flow::Stale) { Flow.unable!(@desk, @row.id, version: @row.lock_version) }
      assert_equal "paid", @row.reload.payment_status
    end
  end

  test "audit failure rolls back proposal, missing config and old preview cannot change the order" do
    ticket = options.first.ticket
    fail_audit = ->(log) { raise "failure" if log.action == "appointment.proposed" }
    begin
      Log.set_callback(:create, :before, fail_audit)
      assert_raises(RuntimeError) { propose }
    ensure
      Log.skip_callback(:create, :before, fail_audit)
    end
    assert_equal "waiting", @row.reload.coordination["state"]
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 35))
    assert_raises(Flow::Stale) { Flow.propose!(@desk, @row.id, version: @row.lock_version, ticket: ticket) }
    @settings.update!(settings: @settings.settings.except("reply_minutes"))
    assert_raises(Catalog::Error) { options }
    assert_nil Flow.deadline(@row.reload)
  end

  test "actual assignments from other apps, true travel gaps, held time, unconfirmed campus and leave" do
    busy = record(@b, "busy", patient_id: @same.id, at: @at, requested_taker_id: @taker.id)
    hold = { "status" => "held", "start_at" => @at.iso8601, "end_at" => (@at + 1.hour).iso8601 }
    data = busy.details.deep_dup
    data["assignment"]["hold"] = hold
    busy.update!(details: data, payment_status: "paying")
    assert_empty options
    assert_empty options(@at - 1.hour)
    assert_empty options(@at + 69.minutes)
    assert_raises(Appointments::Matching::Conflict) { record(@a, "no", requested_taker_id: @taker.id) }
    assert TakerAvailability.for_day(taker: @taker, date: @at.to_date, service: @service, hospital_id: @hospital.id).ranges.empty?
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "08:00", end: "15:00" } ] } } })
    assert_equal 1, options(@at + 70.minutes).size
    assert_equal 1, options(@at - 70.minutes).size
    assert_empty options(@at - 69.minutes)
    busy.update!(details: busy.details.merge("assignment" => { "status" => "invited" }), taker: @taker,
      status: "pending_confirmation", payment_status: "paid", paid: 18800, paid_at: Time.current)
    assert_empty options
    assert_raises(Appointments::Matching::Conflict) do
      record(@a, "manual", hospital_id: nil, hospital_name: "青松医院", at: @at + 70.minutes, requested_taker_id: @taker.id)
    end
    busy.update!(status: "in_service", details: busy.details.merge("fulfillment" => { "ended_at" => (@at + 80.minutes).iso8601,
      "started_at" => @at.iso8601 }))
    assert_empty options(@at + 70.minutes)
    busy.update!(status: "cancelled")
    assert_equal 1, options.size
    leave = { "status" => "pending", "start_at" => @at.iso8601, "end_at" => (@at + 10.minutes).iso8601 }
    @taker.update!(profile: { schedule: @taker.schedule.merge("leaves" => [ leave ]) })
    assert_empty options
  end

  test "patient conflict cannot be bypassed, advisory duplicate requires reconfirmation with a fresh key" do
    first = record
    assert_raises(Appointments::Matching::Conflict) { record(@b, "other", accept_coordination: true) }
    assert_raises(Appointments::Matching::Conflict) { options }
    assert_equal 1, options(@at + 1.hour).size
    @service.update!(rules: @service.rules.merge("requires_presence" => false))
    @values[:service_version] = @service.lock_version
    warning = assert_raises(Appointments::Intake::Duplicate) { record(@b, "warning") }
    assert_equal [ first.order_no ], warning.orders.pluck(:number)
    intake = Appointments::Intake.new(@a)
    assert_raises(Appointments::Intake::Duplicate) { intake.record!(key: "warning", values: @values, duplicate_ticket: warning.ticket) }
    quote = intake.preview(key: "another", values: @values, duplicate_ticket: warning.ticket)
    second = intake.record!(key: "another", values: @values, duplicate_ticket: warning.ticket, ticket: quote.ticket)
    assert_equal second, Appointments::Intake.new(@b).record!(key: "another", values: @values, ticket: quote.ticket)
    assert_raises(Appointments::Intake::Duplicate) { intake.record!(key: "third", values: @values, duplicate_ticket: warning.ticket) }
  end

  test "unavailable named worker does not silently switch; no alternatives and consent keep original choice" do
    @taker.update!(status: 4)
    assert_raises(Appointments::Matching::Conflict) { record(requested_taker_id: @taker.id) }
    alternate = Taker.create!(area: @area, user: @other, name: "许青", nickname: "小许", phone: "13900000999",
      status: 1, profile: @taker.profile)
    assert_raises(Appointments::Matching::Conflict) { record(requested_taker_id: @taker.id, accept_coordination: true) }
    assert_raises(Appointments::Intake::Invalid) { record(accept_coordination: true) }
    alternate.update!(status: 3)
    waiting = record(requested_taker_id: @taker.id, accept_coordination: true)
    assert_equal "coordinating", waiting.status
    assert_equal @taker.id, waiting.details.dig("assignment", "requested_taker_id")
    assert_nil waiting.taker_id
  end

  test "full duration, required skill, specialist approval, actual selection and account are checked again" do
    one, two = %w[英语 日语].map { |name| Skill.create!(kind: 1, enabled: true, name: name) }
    ServiceSkill.replace!(@service, [ [ one.id, two.id ] ])
    @service.update!(rules: @service.rules.merge("no_skill_required" => false, "manual_approval_required" => true))
    @values.merge!(service_version: @service.lock_version, selected_skill_ids: [ two.id ])
    @taker.taker_skills.create!(skill: one, status: 1)
    ability = @taker.taker_skills.create!(skill: two, status: 1, expires_at: @at + 59.minutes)
    @row = record(@a, "specific", at: @at + 5.hours, accept_coordination: true)
    assert_empty options
    @taker.update!(audit: { approved_service_ids: [ @service.id ] })
    assert_empty options
    ability.update!(expires_at: @at + 1.hour)
    ticket = options.first.ticket
    @worker.update!(status: "disabled")
    assert_raises(Appointments::Matching::Conflict) { Flow.propose!(@desk, @row.id, version: 0, ticket: ticket) }
    @worker.update!(status: "active")
    propose
    offer = receive
    ability.update!(expires_at: @at + 59.minutes)
    assert_raises(Appointments::Matching::Conflict) { reply(offer, :agree) }
    @taker.update!(status: 3)
    travel_to(offer.reply_due_at, with_usec: true) { AppointmentReplyExpiryWorker.new.perform }
    assert_equal "expired", @row.reload.coordination["state"]
    assert_equal false, Log.find_by!(target_id: @row.id, action: "appointment.expired").details["available"]
  end

  test "overtime is merged into the original service with one configured travel gap" do
    @settings.update!(settings: @settings.settings.merge("same_site_minutes" => 15))
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "08:00", end: "15:00" } ] } } })
    busy = record(@b, "busy", patient_id: @same.id, at: @at)
    busy.update!(status: "scheduled", taker: @taker, details: busy.details.merge("assignment" => { "status" => "accepted" }),
      payment_status: "paid", paid: busy.payable, paid_at: Time.current)
    extra = record(@b, "extra", patient_id: @same.id, at: @at + 2.hours)
    terms = { "kind" => "overtime", "parent_order_id" => busy.id, "extra_minutes" => 30,
      "extra_hold" => { "start_at" => (@at + 60.minutes).iso8601, "end_at" => (@at + 90.minutes).iso8601 } }
    extra.update!(details: extra.details.merge(terms), payment_status: "paying")
    assert_empty options(@at + 104.minutes)
    assert_equal 1, options(@at + 105.minutes).size
    extra.update!(status: "completed", payment_status: "paid", paid: extra.payable, paid_at: Time.current, completed_at: Time.current)
    assert_empty options(@at + 104.minutes)
    assert_equal 1, options(@at + 105.minutes).size
  end

  test "disabled buyer blocks a saved staff preview and revoked login prevents a response" do
    ticket = options.first.ticket
    @buyer.update!(status: "disabled")
    assert_raises(Catalog::Error) { Flow.propose!(@desk, @row.id, version: 0, ticket: ticket) }
    @buyer.update!(status: "active")
    propose
    assert_raises(Patients::Denied) { receive }
  end

  test "a broken calendar is not zero candidates and replacing the assignee invalidates a pending choice" do
    busy = record(@b, "broken", patient_id: @same.id)
    busy.update!(taker: @taker, details: busy.details.merge("assignment" => { "status" => "unknown" }))
    assert_raises(Catalog::Error) { record(accept_coordination: true) }
    assert_raises(Catalog::Error) { options }
    busy.update!(status: "cancelled", payment_status: "closed")
    propose
    info = receive
    @taker.update!(user: @other)
    assert_raises(Appointments::Matching::Conflict) { reply(info, :agree) }
    assert_equal "notified", @row.reload.coordination["state"]
  end

  test "a new patient conflict between receiving and responding defeats the old choice, even from another app" do
    propose
    info = receive
    existing = record(@b, "external")
    assert_raises(Appointments::Matching::Conflict) { reply(info, :agree) }
    assert_equal "notified", @row.reload.coordination["state"]
    existing.update!(status: "cancelled", payment_status: "closed")
    reply(info, :agree)
    assert_equal "agreed", @row.reload.coordination["state"]
  end

  test "time over midnight needs continuous full coverage in both dates and excludes the original request" do
    at = @at.change(hour: 23, min: 30)
    first = { start: "23:30", end: "24:00" }
    dates = { at.to_date.iso8601 => [ first ], at.tomorrow.to_date.iso8601 => [] }
    @taker.update!(profile: { schedule: { dates: dates } })
    @row = record(@a, "night", at: at, accept_coordination: true)
    assert_empty options(at)
    dates[at.tomorrow.to_date.iso8601] = [ { start: "00:00", end: "00:30", service_ids: [ @service.id ] } ]
    @taker.update!(profile: { schedule: { dates: dates } })
    propose(at)
    assert_equal at, receive.start_at
  end

  test "verify the account only when required, never trust a contact phone or an unpublished setting" do
    @settings.update!(settings: @settings.settings.except("verify_mobile"))
    assert_raises(Appointments::Intake::Invalid) { record }
    @settings.update!(settings: @settings.settings.merge("verify_mobile" => true))
    assert_raises(Appointments::Intake::Invalid) { record }
    @buyer.verify_mobile!("13000009999")
    assert_equal "13000005555", record.details.dig("contact", "phone")
    assert_equal "13000009999", @buyer.reload.verified_mobile
  end

  test "manual hospital, pending time and missing materials do not mean no eligible staff" do
    manual = record(@a, "manual", hospital_id: nil, hospital_name: " 临江医院 ")
    assert_nil manual.hospital_id
    assert_equal "临江医院", manual.details.fetch("hospital_name")
    assert_equal "pending_payment", manual.status
    @taker.update!(status: 4)
    assert_equal "pending_payment", record(@a, "unknown", at: nil).status
    assert_raises(Appointments::Intake::Invalid) { record(@a, "bad-time", at: nil, accept_coordination: true) }
    assert_raises(Catalog::Error) { record(@a, "bad", accept_coordination: true, selected_skill_ids: [ 9999 ]) }
    assert_raises(Catalog::Error) { record(@a, "bad-area", hospital_id: nil, hospital_name: "医院", area_id: 99999) }
    assert_raises(Appointments::Intake::Invalid) { record(@a, "fake", orders: [], candidate_id: @taker.id) }
  end
end
