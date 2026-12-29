require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class AppointmentFulfillmentTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include Devise::Test::IntegrationHelpers

  setup do
    prepare_appointments
    arrival_setup
    sign_in @desk
  end

  test "filter and detail read the same projection for all remaining states" do
    row = booked
    %w[scheduled pending_confirmation dispatch review in_service pending_completion completed cancelled].each do |key|
      row = booked(key: "cancelled", at: @at + 1.day) if key == "cancelled"
      if key.in?(%w[pending_confirmation dispatch review])
        assignment = key == "pending_confirmation" ? {} : { "handoff" => key }
        row.update!(status: "pending_confirmation", taker: nil, details: row.details.merge("assignment" => assignment))
      else
        row.update!(status: key, completed_at: (Time.current if key == "completed"))
      end
      label = { "dispatch" => "待派单", "pending_completion" => "待确认完单", "invited" => "待接单", "expired" => "接单超时" }.fetch(key) { Admins::OrderList::STATES.fetch(key) }
      get admins_orders_path(status: key)
      assert_select "td[data-label='履约状态'] .badge", text: label, count: 1
      get admins_order_path(row)
      assert_select "section.card:first-of-type .card-header .badge", text: label
    end
  end

  test "the same invited row expires in the list and heading even on a stale direct link" do
    row = booked(accept: false)
    { "invited" => row.invitation_due - 1.second, "expired" => row.invitation_due }.each do |key, now|
      travel_to now, with_usec: true
      label = { "dispatch" => "待派单", "pending_completion" => "待确认完单", "invited" => "待接单", "expired" => "接单超时" }.fetch(key) { Admins::OrderList::STATES.fetch(key) }
      get admins_orders_path(status: key)
      assert_select "td[data-label='履约状态'] .badge", text: label, count: 1
      get admins_order_path(row, status: "accepted")
      assert_select "section.card:first-of-type .card-header .badge", text: label
      assert_equal "pending_confirmation", row.reload.status
    end
  end

  test "normal proof is private, early arrival waits until 0930, resolved report returns to verification" do
    row = booked
    travel_to @at - 10.minutes
    args = current(row).merge(note: "门诊大厅服务台旁等候", location: { lat: 30.12543, lng: 120.43212 })
    assert_raises(Patients::Denied) { Arrival.check_in!(@session, row.id, **args) }
    as_worker do
      assert_raises(Catalog::Error) { Arrival.check_in!(@session, row.id, **args) }
      assert_raises(MediaUpload::Invalid) { Arrival.check_in!(@session, row.id, **args, photo: fixture_file_upload("storage.png", "image/jpeg")) }
      Arrival.check_in!(@session, row.id, **args, photo: fixture_file_upload("cover.jpg", "image/jpeg"))
    end
    assert_equal "scheduled", row.reload.status
    assert_equal 0, row.fulfillment["late_minutes"]
    assert_equal @at + 30.minutes, Time.zone.iso8601(row.fulfillment["report_at"])
    refute row.arrival_photos.first.download.start_with?("\xFF\xD8".b)
    request = { version: row.lock_version, evidence: "photo" }
    post arrival_evidence_admins_order_path(row), params: request
    assert_response :success
    assert_equal "image/jpeg", response.media_type
    assert_includes response.headers["Cache-Control"], "no-store"
    get admins_order_path(row)
    refute_includes response.body, "30.12543"
    refute_includes Log.where(category: "appointment").pluck(:details).to_json, "30.12543"
    as_worker do
      travel_to @at + 29.minutes
      Arrival.contact!(@session, row.id, **current(row), result: "unreachable")
      assert_raises(Catalog::Error) { Arrival.report!(@session, row.id, **current(row.reload)) }
      travel_to @at + 30.minutes
      Arrival.report!(@session, row.id, **current(row))
      assert_raises(Catalog::Error) { handle(row.reload, "assist") }
      handle(row, "reached")
      assert_equal :started, verify(row.reload, read_code(row))
    end
    assert_empty PassEntry.where(number: row.order_no)
    post arrival_evidence_admins_order_path(row), params: request
    assert_response :not_found
    assert_raises(Patients::Denied) { handle(row.reload, "cancel") }
  end

  test "ten minutes late, approval at 0925, no automatic settlement, report at 0940 then release" do
    card = pass_card
    row = booked(card: card)
    travel_to @at + 10.minutes
    exception(row)
    assert_raises(Catalog::Error) { read_code(row) }
    handle(row, "reject")
    assert_equal "rejected", row.reload.fulfillment["state"]
    exception(row)
    travel_to @at + 25.minutes
    post fulfillment_admins_order_path(row, page: 2, arrival: "pending"), params: { operation: "approve",
      arrival_date: @at.to_date.iso8601, arrival_time: "09:10", version: row.lock_version, checks: [ "arrival" ], review_note: "现场核实" }
    assert_redirected_to admins_order_path(row, page: 2, arrival: "pending", anchor: "fulfillment")
    assert_equal 10, row.reload.fulfillment["late_minutes"]
    handle(row, "late", contact_result: "已向家人说明")
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    as_worker do
      Arrival.contact!(@session, row.id, **current(row.reload), result: "unreachable")
      travel_to @at + 40.minutes - 1.second
      assert_raises(Catalog::Error) { Arrival.report!(@session, row.id, **current(row.reload)) }
      travel_to @at + 40.minutes
      Arrival.report!(@session, row.id, **current(row))
    end
    assert_equal "scheduled", row.reload.status
    assert_equal :cancelled, handle(row, "absent")
    assert_equal "cancelled", row.reload.status
    assert_empty row.fulfillment
    refute_includes row.details["arrival_history"].to_json, "sealed"
    assert_nil card.reload.activated_at
    assert_equal "closed", card.pass_entries.sole.state
    assert_equal 1, card.remaining["office"]
    assert_equal 0, row.details.dig("unfulfilled", "refund_due")
    get admins_order_path(row)
    assert_select "#fulfillment", text: /已释放 1 次/
    assert_raises(Patients::Denied) { read_code(row) }
  end

  test "owner repeats the same code across apps, five failures lock ten minutes then first use activates exactly once" do
    card = pass_card
    row = booked(card: card)
    travel_to @at
    confirmed(row)
    code = read_code(row)
    assert_match(/\A\d{6}\z/, code)
    assert_raises(Patients::Denied) { read_code(row, @c) }
    assert_raises(Patients::Denied) { read_code(row, @desk) }
    assert_raises(Patients::Denied) { Arrival.code(@b, row.id, version: row.lock_version, arrived: false) }
    get admins_order_path(row)
    refute_includes response.body, row.fulfillment.dig("verification", "sealed")
    refute_includes response.body, ">#{code}<"
    bad = code.reverse == code ? code.tr("0-9", "1-90") : code.reverse
    as_worker do
      4.times { assert_equal :incorrect, verify(row, bad) }
      assert_equal 4, Order.find(row.id).fulfillment.dig("verification", "failures")
      assert_equal code, read_code(row, @b)
      assert_equal :locked, verify(row, bad)
      assert_equal :paused, verify(row, code)
      travel_to @at + 10.minutes - 1.second
      assert_equal code, read_code(row.reload)
      assert_equal :paused, verify(row, code)
      travel_to @at + 10.minutes
      @taker.update!(status: 4, profile: @taker.profile.merge("preferences" => { "excluded_service_ids" => [ @service.id ] }))
      assert_equal :started, verify(row, code)
      assert_raises(Patients::Denied) { verify(row, code) }
    end
    assert_equal "in_service", row.reload.status
    assert_nil row.fulfillment["verification"]
    assert_equal "confirmed", card.pass_entries.sole.state
    assert_equal Time.current, card.reload.activated_at
    assert_equal Time.current + 60.days, card.expires_at
    assert_equal 1, MarketingEvent.where(action: "use", number: row.order_no).count
    assert_equal @at + 250.minutes, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:end_at]
    get admins_order_path(row)
    assert_select "#fulfillment", text: /13:10/
    assert_select "#amount", text: /已核销/
    assert_raises(Patients::Denied) { read_code(row) }
  end

  test "no admin impersonation, revoked access or old review can see evidence or begin" do
    row = booked
    travel_to @at
    as_worker do
      Arrival.check_in!(@session, row.id, **current(row), note: "等候", location: { lat: 30.32, lng: 120.5 },
        missing: [ "photo" ], place: "大厅", reason: "院内禁拍")
    end
    old = row.reload.lock_version
    get admins_order_path(row)
    assert_select "#arrival-approve .modal-dialog-scrollable"
    post arrival_evidence_admins_order_path(row), params: { version: old, evidence: "location" }
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    handle(row, "approve", arrived_at: @at)
    assert_raises(Catalog::Error) { handle(row, "reject") }
    assert_raises(Catalog::Error) { handle(row.reload, "assist", checks: %w[buyer arrival]) }
    assert_raises(Patients::Denied) { verify(row, read_code(row)) }
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").update!(settings: { app_ids: [] })
    assert_raises(Patients::Denied) { handle(row, "assist") }
    post arrival_evidence_admins_order_path(row), params: { version: row.lock_version, evidence: "location" }
    assert_response :forbidden
    get admins_order_path(row)
    assert_response :forbidden
    assert_equal "scheduled", row.reload.status
  end

  test "revoked and stale document versions, payment review, worker restrictions and mid-service expiry veto both paths" do
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1, 2 ]))
    row = booked
    Appointments::Materials.confirm!(@desk, row.id, version: row.lock_version, required: [ 1, 2 ], to_view: [ 1 ])
    owner = Patients::OrderAccess.new(@b)
    grant = ->(allow) { owner.decide!(row.id, type: 1, allow: allow, ticket: owner.review(row.id)[:ticket]) }
    grant.call(true)
    travel_to @at
    confirmed(row.reload)
    code = read_code(row)
    grant.call(false)
    assert_raises(Catalog::Error) { handle(row.reload, "assist") }
    as_worker { assert_raises(Catalog::Error) { verify(row, code) } }
    grant.call(true)
    row.reload
    @patient.increment!(Patient::REVISIONS.fetch(1))
    assert_raises(Catalog::Error) { handle(row, "assist") }
    grant.call(true)
    row.reload.update!(payment: row.payment.merge("issue" => "conflict"))
    assert_raises(Patients::Denied) { handle(row, "assist") }
    row.update!(payment: row.payment.except("issue"))
    @taker.update!(audit: { blocked_service_ids: [ @service.id ] })
    assert_raises(Catalog::Error) { handle(row, "assist") }
    @taker.update!(audit: {})
    skill = Skill.create!(kind: 1, enabled: true, name: "手语")
    ServiceSkill.replace!(@service, [ [ skill.id ] ])
    @service.update!(rules: @service.rules.merge("no_skill_required" => false))
    ability = @taker.taker_skills.create!(skill: skill, status: 1, expires_at: @at + 4.hours - 1.second)
    as_worker { assert_raises(Catalog::Error) { verify(row, code) } }
    ability.update!(expires_at: @at + 4.hours)
    assert_equal :started, handle(row, "assist")
    assert_equal @desk.id, row.reload.fulfillment.dig("assistance", "admin_id")
    assert_nil row.fulfillment["verification"]
    assert_raises(Patients::Denied) { read_code(row) }
    get admins_operation_log_path(Log.find_by!(action: "appointment.assisted"))
    assert_response :success
    assert_includes response.body, "协助开始服务"
    assert_includes response.body, row.order_no
  end

  test "expired, gifted or unverifiable pass cannot start, cancellation releases only the original hold" do
    card = pass_card(deadline: @at + 1.minute)
    row = booked(card: card)
    travel_to @at
    confirmed(row)
    card.update!(gift_key: SecureRandom.hex, gift_until: @at + 1.hour)
    assert_equal :pass_review, handle(row, "assist")
    card.update!(gift_key: nil, gift_until: nil)
    travel_to @at + 1.minute
    assert_equal :pass_review, handle(row.reload, "assist")
    assert_equal row.id, Admins::OrderList.arrival(Order.all, "pass").sole.id
    row.reload
    assert_equal "held", card.pass_entries.sole.state
    assert_equal :cancelled, handle(row, "cancel")
    assert_raises(Patients::Denied) { handle(row.reload, "cancel") }
    assert_equal "closed", card.pass_entries.reload.sole.state
    assert_nil card.reload.activated_at
  end

  %i[conflict pass_review].each do |blocker|
    test "correct answer interrupts failures even when start returns #{blocker}" do
      card = pass_card(deadline: @at + (blocker == :pass_review ? 1.minute : 1.day))
      row = booked(card: card)
      booked(at: @at + 250.minutes, key: "next") if blocker == :conflict
      travel_to @at + 10.minutes
      confirmed(row)
      code = read_code(row)
      previous = current(row)
      as_worker do
        4.times { assert_equal :incorrect, verify(row, "bad") }
        assert_equal code, read_code(row.reload, @b)
        assert_equal 4, row.fulfillment.dig("verification", "failures")
        assert_equal blocker, verify(row, code)
        assert_equal code, read_code(row.reload)
        assert_equal :incorrect, verify(row, "bad")
        assert_equal 1, row.reload.fulfillment.dig("verification", "failures")
        assert_raises(Catalog::Error) { Arrival.verify!(@session, row.id, **previous, code: code) }
        assert_equal blocker, handle(row, "assist")
        assert_equal 1, row.reload.fulfillment.dig("verification", "failures")
        3.times { assert_equal :incorrect, verify(row, nil) }
        assert_equal :locked, verify(row, "bad")
        assert_equal :paused, verify(row, code)
      end
      assert_equal 5, row.reload.fulfillment.dig("verification", "failures")
      assert_equal "scheduled", row.status
      assert_nil row.fulfillment["started_at"]
      assert_equal "held", card.pass_entries.sole.state
      assert_nil card.reload.activated_at
    end
  end

  test "delayed start conflicts with the next commitment without shortening either booking" do
    row = booked
    other = booked(at: @at + 250.minutes, key: "next")
    travel_to @at + 10.minutes
    confirmed(row)
    as_worker { assert_equal :conflict, verify(row, read_code(row)) }
    assert_equal "scheduled", row.reload.status
    assert row.fulfillment["blocked"]
    assert_nil row.fulfillment["started_at"]
    assert_equal @at + 250.minutes, other.reload.scheduled_at
    assert_equal 1, Admins::OrderList.arrival(Order.all, "conflict").count
  end

  test "rescheduling does not discard proof until agreement, then changes the code even in the same round" do
    row = booked
    travel_to @at - 10.minutes
    confirmed(row)
    previous = row.dup
    old = read_code(row)
    version = row.lock_version
    change = Appointments::Change
    at = @at + 1.day
    change.request!(@a, row.id, version: version, kind: "reschedule", at: at)
    assert_equal old, read_code(row.reload)
    choice = change.options(@desk, row.id, version: row.lock_version, at: at).sole
    change.propose!(@desk, row.id, version: row.lock_version, ticket: choice.ticket)
    proposal = change.receive!(@b, row.id, version: row.reload.lock_version)
    change.respond!(@a, row.id, version: proposal[:version], decision: :agree)
    assert_empty row.reload.fulfillment
    assert_equal previous.assignment["attempt_no"], row.assignment["attempt_no"]
    assert_equal 1, row.details["arrangement_revision"]
    assert_nil row.details["arrival_history"].sole["verification"]
    assert_raises(Catalog::Error) { read_code(row) }
    travel_to at
    confirmed(row)
    as_worker do
      assert_raises(Catalog::Error) { Arrival.verify!(@session, row.id, version: version, attempt: row.assignment["attempt_no"], code: old) }
      assert_equal :incorrect, verify(row, old)
      assert_equal :started, verify(row, read_code(row))
    end
  end

  test "reassignment invalidates previous worker, old link, old approval and old proof" do
    row = booked
    confirmed(row)
    code = read_code(row)
    args = current(row)
    replacement = Taker.create!(area: @area, user: @other, name: "江灵", nickname: "小江", status: 1,
      phone: "13000000999", profile: @taker.profile)
    change = Appointments::Change
    change.request!(@b, row.id, version: row.lock_version, kind: "replace", reason: "更换人员")
    choice = change.options(@desk, row.id, version: row.reload.lock_version, at: @at).sole
    change.propose!(@desk, row.id, version: row.lock_version, ticket: choice.ticket)
    proposal = change.receive!(@a, row.id, version: row.reload.lock_version)
    change.respond!(@a, row.id, version: proposal[:version], decision: :agree)
    assert_empty row.reload.fulfillment
    assert_equal replacement.id, row.taker_id
    assert_raises(Patients::Denied) { handle(row, "assist") }
    as_worker(@other) { Appointments::Dispatch.respond!(@c, id: row.id, **current(row), answer: :accept) }
    as_worker { assert_raises(Patients::Denied) { Arrival.verify!(@session, row.id, **args, code: code) } }
    assert_raises(Catalog::Error) { read_code(row.reload) }
  end

  test "cancel after approved exit closes the held use without touching purchase or activation" do
    card = pass_card
    row = booked(card: card)
    confirmed(row)
    change = Appointments::Change
    as_worker { change.exit!(@session, row.id, **current(row), reason: "行程临时受阻") }
    change.resolve!(@desk, row.id, version: row.reload.lock_version, operation: "approve", note: "属实")
    assert_empty row.reload.fulfillment
    change.resolve!(@desk, row.id, version: row.lock_version, operation: "refund", origin: "worker", note: "已核实无法继续")
    assert_equal "cancelled", row.reload.status
    assert_equal "paid", card.pass_purchase.reload.state
    assert_equal "closed", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
  end

  test "a changed wait policy only applies to new confirmations and the correct fifth attempt still starts" do
    row = booked
    travel_to @at
    @settings.update!(settings: @settings.settings.merge("wait_minutes" => 45))
    confirmed(row)
    @settings.update!(settings: @settings.settings.merge("wait_minutes" => 15))
    assert_equal @at + 45.minutes, Time.zone.iso8601(row.reload.fulfillment["report_at"])
    code = read_code(row)
    as_worker do
      4.times { assert_equal :incorrect, verify(row, "wrong") }
      assert_equal :started, verify(row.reload, code)
    end
    assert_equal @at, Time.zone.iso8601(row.reload.fulfillment["started_at"])
    refute row.update(status: "cancelled")
  end

  test "a prior activation keeps its date, actual start is checked even if end crosses expiry" do
    card = pass_card
    first = Time.current.floor(6)
    card.update!(activated_at: first, expires_at: @at + 30.minutes)
    row = booked(card: card)
    travel_to @at + 10.minutes
    confirmed(row)
    assert_equal :started, handle(row, "assist")
    assert_equal first, card.reload.activated_at
    assert_equal @at + 30.minutes, card.expires_at
    assert_equal @at + 250.minutes, Appointments::OvertimeLedger.new(row.reload).expected_end
  end

  test "failed check-in audit rolls back the link, blob, code and history together" do
    row = booked
    callback = ->(log) { raise "no audit" if log.action == "appointment.checked_in" }
    Log.set_callback(:create, :before, callback)
    assert_no_difference [ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ] do
      as_worker do
        assert_raises(RuntimeError) do
          Arrival.check_in!(@session, row.id, **current(row), note: "大厅等候", location: { lat: 29, lng: 121 },
            photo: fixture_file_upload("cover.jpg", "image/jpeg"))
        end
      end
    end
    assert_empty row.reload.fulfillment
    refute row.details["fulfillment_events"]
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "missing original hold proof and wrong holder never substitute a different pass" do
    card = pass_card
    row = booked(card: card)
    travel_to @at
    confirmed(row)
    other = pass_card
    card.update!(holder: @other)
    assert_equal :pass_review, handle(row, "assist")
    card.update!(holder: @buyer)
    MarketingEvent.where(action: "hold", number: row.order_no).delete_all
    assert_equal :pass_review, handle(row.reload, "assist")
    assert_equal "scheduled", row.reload.status
    assert_empty other.pass_entries
    assert_nil card.reload.activated_at
    assert_equal "held", card.pass_entries.sole.state
  end

  test "failed logs and failed use restore the same code, original order, unopened card and ledger" do
    card = pass_card
    row = booked(card: card)
    travel_to @at
    confirmed(row)
    code = read_code(row)
    [ Log, MarketingEvent ].each do |model|
      fail_write = ->(item) { raise "write failed" if item.action.in?(%w[appointment.assisted use]) }
      begin
        model.set_callback(:create, :before, fail_write)
        assert_raises(RuntimeError) { handle(row, "assist") }
        assert_equal "scheduled", row.reload.status
        assert_equal code, read_code(row)
        assert_nil card.reload.activated_at
        assert_equal "held", card.pass_entries.sole.state
        assert_equal 0, Log.where(action: "appointment.assisted").count
      ensure
        model.skip_callback(:create, :before, fail_write)
      end
    end
    assert_equal :started, handle(row, "assist")
    assert_equal "confirmed", card.pass_entries.reload.sole.state
  end
end
