require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_worker"

class AppointmentResponseTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentWorker
  include Devise::Test::IntegrationHelpers

  Flow = Appointments::Dispatch
  Access = Appointments::InvitationAccess
  Materials = Appointments::Materials

  setup do
    prepare_appointments
    @desk = create_authorized_admin!(username: "materialsdesk", role: "customer_service")
    sign_in @desk
    @session = appointment_session(@apps.last, @worker)
    @reader = Patients::OrderAccess.new(@session)
    @owner = Patients::OrderAccess.new(@b)
  end

  test "verified current invitee alone accepts once and retained time needs no new booking or charge" do
    preset([])
    travel_to(@at - 121.minutes)
    row = issued
    args = round(row)
    assert_raises(Patients::Denied) { respond(row) }
    assert_raises(Patients::Denied) { Flow.respond!(@desk, id: row.id, **args, answer: :accept) }
    as_worker do
      assert_raises(Patients::Denied) { Flow.respond!(@b, id: row.id, **args, answer: :accept) }
      assert_raises(Patients::Denied) { Access.assigned(@session, id: row.id, attempt: args[:attempt]) }
      preview = Access.read(@session, id: row.id, attempt: args[:attempt])
      assert_equal args[:version], preview[:version]
      assert_empty preview.keys & %i[contact address documents emergency_contact]
      @service.update!(rules: @service.rules.merge("advance_booking" => 120))
      travel_to(@at - 119.minutes)
      respond(row)
      assert_equal "scheduled", row.reload.status
      assert_equal :accepted, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
      assert_equal "none", Materials.state(row)
      assert_raises(Patients::Denied) { Flow.respond!(@session, id: row.id, **args, answer: :decline, reason: "time") }
      assert_raises(Catalog::Error) { withdraw(row) }
      assert_raises(Patients::Denied) { Access.read(@session, id: row.id, attempt: args[:attempt]) }
      info = Access.assigned(@session, id: row.id, attempt: args[:attempt])
      assert_equal "王明华", info[:patient]
      assert_equal @values[:contact][:phone], info[:contact]["phone"]
      assert_empty info.keys & %i[address documents emergency_contact payment]
    end
    assert_raises(Patients::Denied) { Access.assigned(@session, id: row.id, attempt: args[:attempt]) }
    travel_to(row.invitation_due + 1.second) { Flow.expire!(row.id, args[:attempt]) }
    assert_equal "accepted", row.reload.assignment["status"]
    assert_equal 1, Log.where(action: "appointment.accepted").count
    assert_equal 1, MarketingEvent.where(kind: "checkout", number: row.order_no, action: "settle").count
  end

  test "decline releases only one round, manual re-invites and unique outcomes count independently" do
    row = issued(manual: true)
    assert_nil Flow.statistics(Order.all, @taker)[:rate]
    sign_in create_authorized_admin!(username: "chartops", role: "operator")
    get admins_taker_path(@taker)
    assert_select "#responses", text: /暂无数据/
    assert_select "#responses [role=img][aria-label='暂无接单统计']"
    assert_select "#responses .progress-bar", count: 0
    old = round(row)
    as_worker do
      assert_raises(Catalog::Error) { respond(row, :decline, "phone") }
      respond(row, :decline, "travel")
      assert_nil row.reload.taker_id
      assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
      assert_equal "dispatch", row.assignment["handoff"]
      invite(row)
      assert_raises(Patients::Denied) { Flow.respond!(@session, id: row.id, **old, answer: :accept) }
      withdraw(row.reload)
      invite(row.reload)
      travel_to(row.reload.invitation_due, with_usec: true) do
        assert_raises(Patients::Denied) { respond(row) }
        2.times { Flow.expire!(row.id, row.assignment["attempt_no"]) }
        invite(row.reload)
        respond(row.reload)
      end
    end
    stats = Flow.statistics(Order.all, @taker)
    assert_equal [ 1, 1, 1 ], stats.values_at(:accepted, :declined, :expired)
    assert_in_delta 33.333, stats[:rate], 0.01
    assert_nil Flow.statistics(Order.none, @taker)[:rate]
    get admins_taker_path(@taker)
    assert_select "a[data-taker-metric][href='#responses']", text: /接单.*1 次/m
    assert_select "#responses [role=img][aria-label='接单 1 次，主动拒接 1 次，接单超时 1 次']"
    assert_select "#responses .progress-bar[style='width: 33.3333%']", count: 3
    assert_select "#responses [data-outcome-label=expired] dd", text: "1 次"
    assert_select "#responses", text: /合计\s*3 次.*拒接率\s*33\.33%/m
    assert_equal "pending_confirmation", row.reload.status
    assert_equal "unconfirmed", Materials.state(row)
  end

  test "direct refusal keeps the requested worker and held card, releases only the invited time" do
    card = pass_card
    row = issued(card: card)
    as_worker { respond(row, :decline, "time") }
    assert_equal "review", row.reload.assignment["handoff"]
    assert_equal @taker.id, row.assignment["requested_taker_id"]
    assert_nil row.taker_id
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    assert_raises(Catalog::Error) { invite(row) }
    sign_in create_authorized_admin!(username: "singleops", role: "operator")
    get admins_taker_path(@taker)
    assert_select "#responses .progress-bar", count: 1
    assert_select "#responses .progress-bar.bg-danger[data-outcome=declined][style='width: 100.0%']"
    assert_select "#responses", text: /拒接率\s*100%/m
  end

  test "a real accepted round gates each document and saving missing data does not grant it" do
    row = issued(patient: @same)
    checklist(row, [ 1, 2 ], [ 2 ])
    assert_raises(Patients::Denied) { @owner.review(row.id) }
    assert_raises(Patients::Denied) { Materials.for_owner(@c, row.id) }
    as_worker { respond(row.reload) }
    before = row.reload.assignment
    assert_equal "missing", Materials.state(row)
    [ 1, 2 ].each do |type|
      view = Materials.for_owner(@a, row.id)
      assert_equal @same.id, view[:patient_id]
      Materials.supply!(@a, row.id, **view.slice(:version, :patient_version), type: type, value: "SAMPLE-#{type}999")
      assert_raises(Patients::Conflict) do
        Materials.supply!(@a, row.id, **view.slice(:version, :patient_version), type: type, value: "OLD")
      end
    end
    assert_equal "consent", Materials.state(row.reload)
    assert_equal "pending_confirmation", row.status
    assert_empty @owner.review(row.id)[:authorized]
    assert_raises(Patients::Denied) { grant(row, 1) }
    old = round(row)
    grant(row, 2)
    assert_equal "scheduled", row.reload.status
    assert_equal before, row.assignment
    assert_raises(Patients::Denied) { @reader.read!(row.id, type: 2, **round(row)) }
    as_worker do
      assert_equal "SAMPLE-2999", @reader.read!(row.id, type: 2, **round(row))
      assert_raises(Patients::Denied) { @reader.read!(row.id, type: 1, **round(row)) }
      assert_raises(Patients::Denied) { @reader.read!(row.id, type: 2, **old) }
    end
    assert_equal 1, Log.where(action: "appointment.invited").count
    refute_includes [ row.details, row.snapshot, Log.pluck(:details) ].to_json, "SAMPLE-"
    grant(row, 2, false)
    assert_equal "pending_confirmation", row.reload.status
    assert_equal :accepted, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
  end

  test "correction on two accepted orders revokes only that item and invalidates previous decisions" do
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "15:00" } ] } } })
    rows = [ issued, issued(at: @at + 2.hours, key: "second") ]
    rows.each do |row|
      as_worker { respond(row) }
      checklist(row.reload, [ 1, 2 ], [ 1, 2 ])
      grant(row, 1)
      grant(row, 2)
      assert_equal "scheduled", row.reload.status
    end
    ticket = @owner.review(rows.first.id)[:ticket]
    Patients::Registry.new(@a).update!(@patient.id, version: @patient.lock_version, values: { id_number: "CHANGED-1111" })
    rows.each do |row|
      assert_equal [ 2 ], @owner.review(row.id)[:authorized]
      assert_equal "pending_confirmation", row.reload.status
      as_worker do
        assert_equal "TEST-ONLY-91", @reader.read!(row.id, type: 2, **round(row))
        assert_raises(Patients::Denied) { @reader.read!(row.id, type: 1, **round(row)) }
      end
    end
    assert_raises(Patients::Conflict) { @owner.decide!(rows.first.id, type: 1, allow: true, ticket: ticket) }
    checklist(rows.first, [ 2 ], [ 2 ])
    assert_equal "scheduled", rows.first.reload.status
    checklist(rows.first, [ 1, 2 ], [ 1, 2 ])
    assert_equal [ 2 ], @owner.review(rows.first.id)[:authorized]
  end

  test "missing configuration stays manual, configured reminders and overdue are per request, never cancel" do
    row = issued(patient: @same)
    as_worker { respond(row) }
    checklist(row.reload, [ 1 ])
    assert_nil Materials.current(row.reload)["due_at"]
    @settings.update!(settings: @settings.settings.merge("material_minutes" => 60))
    Setting.create!(key: "notifications", settings: { events: { Materials::REMINDER => { lead_minutes: 10 } } })
    checklist(row, [ 1, 2 ])
    due = Time.zone.iso8601(Materials.current(row.reload).fetch("due_at"))
    travel_to(due - 10.minutes, with_usec: true) do
      2.times { Materials.follow_up! }
      log = Log.where(action: Materials::REMINDER).sole
      assert_equal :pending, Appointments::InvitationNotice.publish(log.id)
      Setting.find_by!(key: "notifications").update!(settings: {})
      assert_nil Appointments::InvitationNotice.publish(log.id)
    end
    travel_to(due + 1.second) do
      get admins_orders_path(status: "overdue")
      assert_select 'nav[aria-label="材料进度"] a.active', text: "补交超时"
      assert_select 'td[data-label="办理进度"]', text: "待补材料（补交超时）"
      assert_select "td.order-progress .badge", count: 0
      assert_select "td.marketing-status", text: "已接单"
      get admins_orders_path(status: "accepted", material: "overdue")
      assert_select "tbody tr", count: 1
      get admins_orders_path(material: "missing")
      assert_select "tbody tr", count: 1
      2.times { Materials.follow_up! }
      log = Log.where(action: "appointment.material_overdue").sole
      assert_equal :pending, Appointments::InvitationNotice.publish(log.id)
      assert_equal "pending_confirmation", row.reload.status
      assert_equal "covered", row.payment_status
      checklist(row, [])
      assert_equal "scheduled", row.reload.status
      assert_nil Appointments::InvitationNotice.publish(log.id)
    end
  end

  test "qualification changes, expired rounds and failed logs cannot force acceptance" do
    row = issued
    as_worker do
      @hospital.update!(enabled: false)
      assert_raises(ServiceBooking::Unavailable) { respond(row) }
      @hospital.update!(enabled: true)
      profile = @taker.profile
      @taker.update!(profile: profile.merge("schedule" => {}))
      assert_raises(Appointments::Matching::Conflict) { respond(row) }
      @taker.update!(profile: profile)
      failure = ->(log) { raise "rollback" if log.action == "appointment.accepted" }
      begin
        Log.set_callback(:create, :before, failure)
        assert_raises(RuntimeError) { respond(row) }
      ensure
        Log.skip_callback(:create, :before, failure)
      end
      assert_equal "invited", row.reload.assignment["status"]
      checklist(row, [ 2 ], [ 2 ])
      assert_raises(Patients::Conflict) { respond(row) }
      respond(row.reload)
      grant(row, 2)
      assert_equal "scheduled", row.reload.status
      @taker.update!(status: 3)
      assert_raises(Patients::Denied) { @reader.read!(row.id, type: 2, **round(row)) }
      @taker.update!(status: 1)
      original = row.details
      [ { "location_revision" => 2 }, { "fulfillment" => { "ended_at" => Time.current.iso8601 } } ].each do |change|
        row.update!(details: original.merge(change))
        assert_raises(Patients::Denied) { @reader.read!(row.id, type: 2, **round(row)) }
        assert_raises(Patients::Denied) { Access.assigned(@session, id: row.id, attempt: row.assignment["attempt_no"]) }
      end
      row.update!(details: original, status: "cancelled")
      assert_raises(Patients::Denied) { @reader.read!(row.id, type: 2, **round(row)) }
    end
  end

  test "list filters match badges and current checklists across all three order entry points" do
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "15:00" } ] } } })
    pending = issued
    ready = issued(at: @at + 2.hours, key: "ready")
    as_worker do
      respond(pending)
      respond(ready)
    end
    checklist(ready.reload, [ 1 ])
    checklist(pending.reload, [ 1 ], [ 1 ])
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |origin|
      filters = origin.merge(app_id: @apps.first.id, payment_status: "covered", date_range: Date.current.iso8601)
      get admins_orders_path(filters.merge(status: "accepted"))
      assert_select "tbody tr", count: 1, text: /#{pending.order_no}/
      assert_select "td.marketing-status", text: "已接单"
      assert_select 'td[data-label="办理进度"]', text: "待逐项授权"
      combination = filters.merge(status: "accepted", material: "consent")
      assert_select "nav a[href=?]", admins_orders_path(combination), text: "待逐项授权"
      get admins_orders_path(combination)
      assert_select "nav a.active", text: "已接单"
      assert_select "nav a.active", text: "待逐项授权"
      assert_select "a[href=?]", admins_orders_path(origin), text: /重置筛选/
      get css_select("tbody a.btn-info").sole["href"]
      assert_select "section.card:first-of-type .card-header .badge", text: "已接单"
      get admins_order_path(pending, origin.merge(status: "scheduled"))
      assert_select "section.card:first-of-type .card-header .badge", text: "已接单"
      get admins_order_path(pending, combination)
      assert_select "a[href=?]", admins_orders_path(combination), text: /返回预约订单/
      get admins_orders_path(filters.merge(status: "scheduled", material: "ready"))
      assert_select "tbody tr", count: 1, text: /#{ready.order_no}/
      assert_select "td.marketing-status", text: "待服务"
      get admins_orders_path(filters.merge(status: "pending_confirmation"))
      assert_select "h2", text: "暂无符合条件的订单"
      get admins_orders_path(filters.merge(status: "materials"))
      assert_select "nav a.active", text: "材料待办"
      assert_select "tbody tr", count: 1, text: /#{pending.order_no}/
    end
    pending.reload.update!(details: pending.details.merge("location_revision" => 1))
    get admins_orders_path(material: "consent")
    assert_select "tbody tr", count: 0
    get admins_orders_path(material: "unconfirmed")
    assert_select "tbody tr", count: 1, text: /#{pending.order_no}/
  end

  test "the scoped order checklist changes the same order, masks documents and rejects a stale or revoked form" do
    row = issued
    as_worker { respond(row) }
    context = { owner: @buyer.id, patient: @patient.id, status: "materials", page: 2, app_id: @apps.first.id }
    get admins_orders_path(context.except(:page))
    assert_select "tbody tr", text: /已接单.*待核清单/m
    get admins_order_path(row, context)
    assert_select "#confirm-materials input[type=radio]", count: 6
    assert_select "#withdraw-invitation", count: 0
    payload = { version: row.reload.lock_version, list: { "1" => "view", "2" => "save" } }
    post materials_admins_order_path(row, context), params: payload
    assert_redirected_to admins_order_path(row, context.merge(anchor: "materials"))
    follow_redirect!
    assert_select "#materials", text: /待逐项授权/
    assert_select "a[href=?]", admins_orders_path(context)
    refute_includes response.body, @patient.id_number
    refute_includes response.body, @patient.insurance_number
    post materials_admins_order_path(row, context), params: payload
    assert flash[:alert]
    assert_equal 1, Log.where(action: "appointment.checklist").count
    event = Log.find_by!(action: "appointment.checklist")
    get admins_operation_log_path(event)
    assert_response :ok
    assert_includes response.body, "身份证、医保卡"
    get admins_taker_path(@taker)
    assert_response :forbidden
    sign_in create_authorized_admin!(username: "responseops", role: "operator")
    get admins_taker_path(@taker)
    assert_response :ok
    assert_select "section[aria-label='人员身份与关键指标'] .row-cols-auto", text: /公开评价/
    assert_select "#responses", text: /拒接率/
    assert_select "#public-rating", text: /下单人公开评分/
    get admins_order_path(row, owner: @buyer.id, patient: @same.id)
    assert_response :not_found
    sign_in @desk
    Setting.find_by!(key: "admin_user_access:#{@desk.id}").delete
    post materials_admins_order_path(row), params: payload.merge(version: row.reload.lock_version)
    assert_response :forbidden
  end

  test "home location and current contact are visible only after acceptance and the next role switch removes access" do
    @service.update!(location_type: "home")
    @values.merge!(hospital_id: nil, address: "南山路 82 号", service_version: @service.lock_version)
    row = issued
    as_worker do
      before = Access.read(@session, id: row.id, attempt: row.assignment["attempt_no"])
      assert_empty before.keys & %i[address contact]
      respond(row)
      after = Access.assigned(@session, id: row.id, attempt: row.assignment["attempt_no"])
      assert_equal @values[:address], after[:address]
      assert_equal @values[:contact][:phone], after[:contact]["phone"]
    end
    assert_raises(Patients::Denied) { Access.assigned(@session, id: row.id, attempt: row.assignment["attempt_no"]) }
  end

  test "accepted and reminder notices stop after the order closes and contain no submitted materials" do
    row = issued
    as_worker { respond(row) }
    checklist(row.reload, [ 1 ], [ 1 ])
    event = Log.find_by!(action: "appointment.accepted")
    notice = Log.find_by!(action: "appointment.material_needed")
    local = Class.new(Appointments::InvitationNotice) do
      def self.verified_target(_order, recipient)
        { channel_type: "wecom_group", channel_key: "isolated-#{recipient.join('-')}" }
      end
    end
    assert_difference("Notification.count", 2) do
      2.times { [ event, notice ].each { |log| local.publish(log.id) } }
    end
    refute_includes Notification.all.map(&:attributes).to_json, @patient.id_number
    row.reload.update!(status: "cancelled")
    assert_nil local.publish(event.id)
    assert_nil local.publish(notice.id)
  end

  test "only an authenticated owner can add consent and removing a requirement permanently discards it" do
    row = issued
    as_worker { respond(row) }
    checklist(row.reload, [ 1 ], [ 1 ])
    gateway = Appointments::PatientOrders.new
    facts = gateway.lock_current!(row.id)
    forged = facts.materials.merge("authorized_documents" => [ 1 ], "assignment" => facts.assignment_key,
      "revisions" => { "1" => @patient.id_revision })
    assert_raises(Patients::Denied) { gateway.replace_materials!(facts, forged) }
    assert_raises(Patients::Denied) { gateway.replace_materials!(facts, forged, session: @c) }
    assert_raises(Patients::Denied) { @reader.review(row.id) }
    grant(row, 1)
    checklist(row.reload, [], [])
    checklist(row.reload, [ 1 ], [ 1 ])
    assert_empty @owner.review(row.id)[:authorized]
    assert_equal "pending_confirmation", row.reload.status
    as_worker { assert_raises(Patients::Denied) { @reader.read!(row.id, type: 1, **round(row)) } }
  end

  test "an active invitation still needs a current session, an undisputed payment and the original worker" do
    row = issued
    as_worker do
      row.update!(payment: row.payment.merge("issue" => "invalid"))
      assert_raises(Patients::Denied) { respond(row) }
      assert_raises(Catalog::Error) { checklist(row, []) }
      row.update!(payment: row.payment.except("issue"))
      old = row.details
      row.update!(details: old.merge("assignment" => row.assignment.merge("taker_user_id" => @other.id)))
      assert_raises(Patients::Denied) { respond(row) }
      row.update!(details: old)
      UserApp.find_by!(user: @worker).update!(sessions: {})
      assert_raises(Patients::Denied) { respond(row) }
    end
    assert_equal "invited", row.reload.assignment["status"]
  end

  test "supplement alone advances a save-only checklist and failed audit rolls everything back" do
    row = issued(patient: @same)
    as_worker { respond(row) }
    checklist(row.reload, [ 1 ])
    input = Materials.for_owner(@a, row.id).slice(:version, :patient_version).merge(type: 1, value: "DEMO-9898")
    failure = ->(log) { raise "rollback" if log.action == "appointment.ready" }
    begin
      Log.set_callback(:create, :before, failure)
      assert_raises(RuntimeError) { Materials.supply!(@b, row.id, **input) }
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_nil @same.reload.id_number
    assert_equal "missing", Materials.state(row.reload)
    Materials.supply!(@b, row.id, **input)
    assert_equal "scheduled", row.reload.status
    assert_empty @owner.review(row.id)[:authorized]
    assert_equal 1, Log.where(action: "appointment.ready").count
    assert_equal 1, Log.where(action: "appointment.invited").count
    assert_equal 1, MarketingEvent.where(kind: "checkout", number: row.order_no, action: "settle").count
  end

  private

  def preset(values)
    @service.update!(rules: @service.rules.merge("required_documents" => values))
    @values[:service_version] = @service.lock_version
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
