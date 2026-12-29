require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/mini_program_staff_orders"

class MiniProgramStaffScheduleEditsTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders
  include ActiveRecord::Assertions::QueryAssertions

  EDIT = "staff/schedule/edit"
  PREVIEW = "staff/schedule/preview"
  CONFIRM = "staff/schedule/confirm"

  setup do
    prepare_staff
    @day = @at.to_date.iso8601
    @weekday = @at.to_date.cwday.to_s
  end

  test "staff review their week across apps without publishing any buyer, payment or assignment identifiers" do
    staff_booking
    accept_staff_order
    second = hold
    refute_equal @row.app_id, second.app_id
    before = [ @row, second ].map { |row| row.reload.attributes }
    draft = view = nil
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      page = read(@weekday)
      assert_equal %w[day services slots source state version], page.keys.sort
      assert_equal [ "weekly", "scheduled", [ slot("09:00", "12:00") ] ], page.values_at("source", "state", "slots")
      assert_includes page["services"], { "id" => @service.id, "name" => @service.name }
      draft = rest(page)
      view = preview(draft)
    end
    assert_equal true, view["contact_required"]
    assert_equal [ affected("accepted", @at, @at + 1.hour), affected("held", @at + 7.days, @at + 7.days + 1.hour) ], view["affected"]
    [ @row.order_no, second.order_no, attempt, @patient.name, @patient.phone, @taker.name, @hospital.name ].each do |value|
      refute_includes response.body, value
    end
    assert_equal "[FILTERED]", request.filtered_parameters["version"]
    assert_no_difference("Notification.count") do
      assert_difference("history.count", 1) { save(draft, view) }
    end
    assert_equal before, [ @row, second ].map { |row| row.reload.attributes }
    assert_equal [ "user", "User", @worker.id, "personnel" ], history.sole.values_at(:source, :actor_type, :actor_id, :category)
    assert_equal [ @row.id, second.id ], history.sole.details.fetch("affected").pluck("id")
    refute_includes history.sole.details.to_json, @row.order_no
    assert_empty @taker.reload.schedule["weekly"][@weekday]
    assert_raises(Appointments::Matching::Conflict) { hold(14) }
    assert_no_difference("history.count") { save(draft, view, status: :conflict) }
  end

  test "single-date replacement, adjacent slots, service restrictions and restore use the actual inherited week" do
    staff_booking
    accept_staff_order
    page = read
    assert_equal "weekly", page["source"]
    first = slot("09:00", "10:30")
    last = slot("10:30", "24:00", [ @service.id ])
    draft = work(page, last, first)
    view = preview(draft)
    assert_equal [ "date", "scheduled", [ first, last ], false, [] ], view.values_at("source", "state", "slots", "contact_required", "affected")
    save(draft, view)
    weekly = rest(read(@weekday))
    weekly_view = preview(weekly)
    assert_empty weekly_view["affected"]
    save(weekly, weekly_view)
    assert_equal [ first, last ], read["slots"]
    restore = rest(read).merge("mode" => "restore")
    impact = preview(restore)
    assert_equal [ "weekly", "rest", true ], impact.values_at("source", "state", "contact_required")
    assert_equal "accepted", impact["affected"].sole["kind"]
    save(restore, impact)
    assert_not @taker.reload.schedule["dates"].key?(@day)
    assert_empty read["slots"]
    preview(rest(read).merge("mode" => "restore"), status: :unprocessable_content)
  end

  test "a crossing appointment is affected once by a one-minute gap on day two" do
    @taker.update!(profile: { schedule: { weekly: (1..7).index_with { [ { start: "00:00", end: "24:00" } ] } } })
    @service.update!(duration: 240)
    @at = @at.change(hour: 22)
    staff_booking
    accept_staff_order
    tomorrow = read(@at.tomorrow.to_date.iso8601)
    draft = work(tomorrow, slot("00:01", "24:00"))
    view = preview(draft)
    assert_equal [ affected("accepted", @at, @at + 4.hours) ], view["affected"]
    save(draft, view)
    assert_equal [ @row.id ], history.sole.details.fetch("affected").pluck("id")
  end

  test "the round, a new hold, acceptance and an expired invitation each invalidate confirmation" do
    staff_booking
    draft = rest(read(@weekday))
    offered = preview(draft)
    assert_equal "invited", offered["affected"].sole["kind"]
    travel_to(@row.invitation_due, with_usec: true) do
      save(draft, offered, status: :conflict)
      assert_empty preview(draft)["affected"]
    end
    accept_staff_order
    save(draft, offered, status: :conflict)
    accepted = preview(draft)
    hold
    save(draft, accepted, status: :conflict)
    both = preview(draft)
    old_version = version
    @row.update_columns(details: @row.details.merge("assignment" => @row.assignment.merge("attempt_no" => "000000000001")))
    assert_equal old_version, version
    save(draft, both, status: :conflict)
    changed = preview(draft)
    assert_equal both["affected"], changed["affected"]
    refute_equal both["confirmation"], changed["confirmation"]
    assert_empty history
  end

  test "an extension occupies the parent once and releasing it invalidates the original proof" do
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 30, unit_cents: 3000 }))
    staff_booking
    accept_staff_order
    travel_to @at + 1.minute
    staff_request("#{assignment}/arrival", { version: version, note: "样本到场", location: nil, missing: %w[location photo],
      reason: "定位失败并禁拍", place: "示例服务台" })
    Appointments::Fulfillment.handle!(@desk, @row.id, version: version, operation: "approve", checks: %w[arrival],
      note: "虚构到场核实", arrived_at: Time.zone.iso8601(@row.fulfillment["submitted_at"]))
    code = Appointments::Fulfillment.code(@a, @row.id, version: version, arrived: true)
    staff_request("#{assignment}/start", { version: version, code: code })
    owner = Appointments::Overtime.new(@a)
    quote = owner.preview(@row.id, version: version, minutes: 30)
    owner.propose!(@row.id, version: version, minutes: 30, ticket: quote.fetch("ticket"))
    offer = staff_request("#{assignment}/overtime")
    staff_request("#{assignment}/overtime/response", offer.slice("version", "confirmation").merge(
      "decision" => "agree", "minutes" => 30, "payable" => 3000))
    extra = Order.find(owner.purchase!(@row.id, version: version))
    draft = work(read, slot("08:00", "11:01"))
    before = preview(draft)
    assert_equal [ affected("serving", @at + 1.minute, @at + 91.minutes) ], before["affected"]
    refute_includes response.body, extra.order_no
    extra.touch
    save(draft, before, status: :conflict)
    updated = preview(draft)
    refute_equal before["confirmation"], updated["confirmation"]
    assert_equal before["affected"], updated["affected"]
    owner.cancel_payment!(@row.id, version: version, segment: extra.id)
    save(draft, updated, status: :conflict)
    assert_equal "cancelled", extra.reload.status
    assert_empty preview(draft)["affected"]
    assert_empty history
  end

  test "a payment under review is still busy and a cancelled or released hold drops out" do
    row = hold
    draft = rest(read(@weekday))
    held = preview(draft)
    assert_equal "held", held["affected"].sole["kind"]
    row.update!(payment_status: "paying")
    save(draft, held, status: :conflict)
    checking = preview(draft)
    assert_equal "payment_unknown", checking["affected"].sole["kind"]
    row.update!(payment_status: "unpaid")
    Appointments::Cancellation.request!(@b, row.id, version: row.lock_version, reason: "time")
    assert_equal "released", row.reload.assignment.dig("hold", "status")
    save(draft, checking, status: :conflict)
    cleared = preview(draft)
    assert_equal false, cleared["contact_required"]
    assert_empty cleared["affected"]
    save(draft, cleared)
    refute history.sole.details.key?("affected")
  end

  test "the original roster, service catalog and exact proposal are all bound even without an impact" do
    before = rest(read)
    original = preview(before)
    save(work(read, slot("09:00", "23:00")), original, status: :conflict)
    save(before, original.merge("confirmation" => "a" * 64), status: :conflict)
    other = @at.tomorrow.to_date.iso8601
    assert_equal [ "none", "unset", [] ], read(other).values_at("source", "state", "slots")
    change = rest(read(other))
    save(change, preview(change))
    save(before, original, status: :conflict)
    preview(before, status: :conflict)
    restore = rest(read(other)).merge("mode" => "restore")
    save(restore, preview(restore))
    save(before, original, status: :conflict)
    current = rest(read)
    checked = preview(current)
    @service.update!(enabled: false)
    save(current, checked, status: :conflict)
    page = read
    refute_includes page["services"].pluck("id"), @service.id
    preview(work(page, slot("09:00", "10:00", [ @service.id ])), status: :unprocessable_content)
    assert_equal 2, history.count
  end

  test "reject selector injection, inherited authority, ambiguous time, bad scope and malformed legacy data" do
    %w[0 8 01 2026-02-29 2025-1-01 1&day=2 1&worker=1].each { |bad| read(bad, status: :bad_request) }
    staff_request(EDIT, status: :bad_request)
    page = read
    data = rest(page)
    [ data.merge("day" => 1), data.except("slots"), data.merge("affected" => []), data.merge("taker_id" => @taker.id),
      data.merge("version" => "x") ].each { |bad| preview(bad, status: :bad_request) }
    staff_request(CONFIRM, data, status: :bad_request)
    staff_request("#{PREVIEW}?override=true", data, status: :bad_request)
    good = slot("09:00", "10:30")
    [ [], [ good.except("service_ids") ], [ good.merge("scope" => "all") ], [ good, slot("10:29", "11:00") ],
      [ slot("23:00", "01:00") ], [ slot("09:00", "09:00") ], [ slot("24:00", "24:00") ],
      [ slot("9:00", "11:00") ], [ slot("13:00", "24:01") ] ].each do |rows|
      preview(work(page, *rows), status: :unprocessable_content)
    end
    [ [], [ @service.id.to_s ], [ 0 ], [ 9_007_199_254_740_992 ], [ false ], [ @service.id ] * 2 ].each do |ids|
      preview(work(page, good.merge("service_ids" => ids)), status: :unprocessable_content)
    end
    preview(data.merge("mode" => "delete"), status: :unprocessable_content)
    preview(data.merge("slots" => [ good ]), status: :unprocessable_content)
    preview(rest(read(@weekday)).merge("mode" => "restore"), status: :unprocessable_content)
    @taker.update!(profile: { schedule: { dates: { @day => false } } })
    read(@day, status: :conflict)
    assert_empty history
  end

  test "a different app, revoked role or stale login cannot transfer a staff edit" do
    read(@day, headers: {}, status: :unauthorized)
    read(@day, headers: headers_for(@token), status: :conflict)
    read(@day, app: @apps.first, status: :unauthorized)
    draft = rest(read)
    view = preview(draft)
    other_login = switch(token_for(@binding))
    save(draft, view, headers: other_login, status: :conflict)
    switch(@token, "user")
    save(draft, view, status: :conflict)
    @headers = switch(@token)
    save(draft, view, status: :conflict)
    fresh = rest(read)
    proof = preview(fresh)
    @taker.update!(status: 3)
    save(fresh, proof, status: :conflict)
    assert_empty history
  end

  test "failed history write rolls back, rest status and other preferences remain unchanged" do
    leave = { "status" => "approved", "start_at" => (@at + 2.days).iso8601, "end_at" => (@at + 2.days + 60.minutes).iso8601 }
    @taker.update!(status: 4, profile: @taker.profile.merge("schedule" => @taker.schedule.merge("leaves" => [ leave ]),
      "preferences" => { "excluded_service_ids" => [ @service.id ] }))
    original = @taker.reload.profile
    draft = rest(read)
    view = preview(draft)
    failure = ->(log) { raise ActiveRecord::RecordNotSaved if log.action == "taker.schedule" }
    begin
      Log.set_callback(:create, :before, failure)
      save(draft, view, status: :conflict)
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_empty history
    assert_equal original, @taker.reload.profile
    save(draft, view)
    assert_equal 4, @taker.reload.status
    assert_equal [ leave ], @taker.schedule["leaves"]
    assert @taker.excluded?(@service.id)
  end

  private

  def history = Log.where(action: "taker.schedule", target_type: "Taker", target_id: @taker.id)
  def read(day = @day, **options) = staff_request("#{EDIT}?day=#{day}", **options)
  def rest(page) = page.slice("day", "version").merge("mode" => "rest", "slots" => [])
  def work(page, *slots) = rest(page).merge("mode" => "work", "slots" => slots)
  def slot(start, finish, ids = nil) = { "start" => start, "end" => finish, "service_ids" => ids }
  def preview(draft, **options) = staff_request(PREVIEW, draft, **options)
  def affected(kind, from, to) = { "kind" => kind, "from" => from.utc.iso8601(3), "to" => to.utc.iso8601(3) }

  def hold(days = 7)
    record(@b, "hold_#{days}", at: @at + days.days, patient_version: @patient.reload.lock_version,
      service_version: @service.lock_version, requested_taker_id: @taker.id)
  end

  def save(draft, view, **options)
    saved = staff_request(CONFIRM, draft.merge("confirmation" => view.fetch("confirmation")), **options)
    return unless options.empty?

    assert_equal "[FILTERED]", request.filtered_parameters["confirmation"]
    assert_equal view, saved.except("previous_version").merge("version" => saved.fetch("previous_version"))
    refute_equal view["version"], saved["version"]
    assert_equal saved["version"], read(draft.fetch("day"))["version"]
  end
end
