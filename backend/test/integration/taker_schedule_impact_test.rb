require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class TakerScheduleImpactTest < ActionDispatch::IntegrationTest
  include AppointmentService

  setup do
    @admin = create_authorized_admin!(username: "shift_editor", role: "operator")
    sign_in @admin
    @day = @at.to_date.iso8601
    @weekly = @at.to_date.cwday.to_s
    @rest = { mode: "rest" }
  end

  test "review the entire week across sources, preserve orders and block new work" do
    first = booked
    second = hold(@b, @at + 7.days)
    assert_not_equal first.app_id, second.app_id
    unrelated = booked(key: "other", at: @at.tomorrow)
    before = [ first, second, unrelated ].map { |order| order.reload.attributes }
    draft = edit(@weekly)
    edits = { @weekly => @rest }
    proof = review_shift(draft, edits, [ first, second ])
    assert_select "[data-schedule-review]", text: /已接未开始.*原单已保留时段/m
    assert_select "[data-schedule-review]", text: /09:00.*13:00/m
    [ @patient.name, @patient.phone, @buyer.nickname, unrelated.order_no ].each { |value| refute_includes response.body, value }
    assert_no_difference("Notification.count") do
      assert_difference("history.count", 1) { save_shift(draft, edits, proof) }
    end
    assert_redirected_to schedule_admins_taker_path(@taker, q: "小林", page: 2, month: @at.to_date.beginning_of_month.iso8601)
    assert_equal before, [ first, second, unrelated ].map { |order| order.reload.attributes }
    assert_empty @taker.reload.schedule["weekly"][@weekly]
    assert_raises(Appointments::Matching::Conflict) { hold(@b, @at + 14.days) }
    entry = history.sole
    assert_equal @admin.id, entry.actor_id
    assert_equal [ first.id, second.id ], entry.details.fetch("affected").pluck("id")
    assert_equal @at, Time.zone.iso8601(entry.details["affected"].first.fetch("from"))
    assert_not_includes entry.details.to_json, first.order_no
    get admins_operation_log_path(entry)
    assert_response :ok
    assert_includes response.body, "2 笔"
    assert_no_difference("history.count") { save_shift(draft, edits, proof) }
    assert_match(/已变化/, flash[:alert])
  end

  test "date takes precedence, preserving coverage across adjacent slots needs no confirmation" do
    row = booked
    save_shift(edit(@day), { @day => work(slot("09:00", "10:30"), slot("10:30", "13:00", @service)) })
    assert_response :see_other
    save_shift(edit(@weekly), { @weekly => @rest })
    assert_response :see_other
    assert_not history.last.details.key?("affected")
    draft = edit(@day)
    edits = { @day => { mode: "restore" } }
    proof = review_shift(draft, edits, [ row ])
    assert_select "[data-schedule-review]", text: /恢复每周排班/
    save_shift(draft, edits, proof)
    assert_response :see_other
    assert_not @taker.reload.schedule["dates"].key?(@day)
    assert_equal [ row.id ], history.last.details.fetch("affected").pluck("id")
  end

  test "one minute or one excluded project on the next day matters, only once per parent" do
    full = [ { "start" => "00:00", "end" => "24:00" } ]
    @taker.update!(profile: { schedule: { weekly: (1..7).index_with { full } } })
    row = booked(at: @at.change(hour: 22))
    other = @service.dup
    other.code = nil
    other.update!(name: "其他项目")
    day2 = @at.tomorrow.to_date.iso8601
    draft = edit(@day)
    first = { @day => work(slot("00:00", "23:59")), day2 => work(slot("00:00", "01:00"), slot("01:00", "02:00", other)) }
    proof = review_shift(draft, first, [ row ])
    assert_select "[data-schedule-review]", text: /22:00.*#{day2} 02:00/m
    assert_not_equal proof, review_shift(draft, first.except(@day), [ row ], proof)
    assert_difference("history.count", 2) { save_shift(draft, first, proof) }
    assert_equal [ [ row.id ], [ row.id ] ], history.map { |entry| entry.details.fetch("affected").pluck("id") }
    # Losing the next earlier minute still matters despite the gap on day two.
    review_shift(edit(@day), { @day => work(slot("00:00", "23:58")) }, [ row ])
  end

  test "expired invitations fall out and confirmation of an old impact cannot silently publish" do
    offered = booked(accept: false)
    draft = edit(@day)
    changes = { @day => @rest }
    proof = review_shift(draft, changes, [ offered ])
    assert_select "[data-schedule-review]", text: /待接邀请/
    travel_to(offered.invitation_due, with_usec: true) do
      assert_equal offered.invitation_due, Time.current
      assert_no_difference("history.count") { save_shift(draft, changes, proof) }
      assert_response :unprocessable_content
      refute_includes response.body, offered.order_no
      assert_select "[data-schedule-error]", text: /预约情况已变化/
      save_shift(draft, changes)
      assert_response :see_other
    end
    assert_empty @taker.reload.schedule["dates"][@day]
  end

  test "changed appointment, changed batch, forged confirmation and a new hold all require another review" do
    row = booked(accept: false)
    draft = edit(@weekly)
    edits = { @weekly => @rest }
    proof = review_shift(draft, edits, [ row ], "fake")
    as_worker { Appointments::Dispatch.respond!(@session, id: row.id, **current(row), answer: :accept) }
    accepted = review_shift(draft, edits, [ row ], proof)
    assert_not_equal proof, accepted
    assert_select "[data-schedule-review] [role=alert]", text: /重新核对/
    plus = edits.merge(@at.tomorrow.to_date.cwday.to_s => @rest)
    assert_not_equal accepted, review_shift(draft, plus, [ row ], accepted)
    another = hold(@b, @at + 7.days)
    refreshed = review_shift(draft, edits, [ row, another ], accepted)
    assert_not_equal refreshed, accepted
    save_shift(draft, edits, refreshed)
    assert_response :see_other
  end

  test "use actual start and supplementary holds, a released segment cannot be applied from old review" do
    serving
    first = settle(reserve)
    waiting = reserve
    draft = edit(@day)
    edits = { @day => work(slot("07:00", "14:10")) }
    proof = review_shift(draft, edits, [ @row ])
    assert_select "[data-schedule-review]", text: /09:10.*15:10/m
    assert_not_includes css_select("[data-schedule-review]").sole.text, first.order_no
    @owner.cancel_payment!(@row.id, version: version, segment: waiting.id)
    assert_equal "cancelled", waiting.reload.status
    assert_no_difference("history.count") { save_shift(draft, edits, proof) }
    assert_select "[data-schedule-review]", count: 0
    review_shift(draft, { @day => work(slot("07:00", "14:09")) }, [ @row ])
    assert_select "[data-schedule-review]", text: /09:10.*14:10/m
    save_shift(draft, edits)
    assert_response :see_other
    assert_equal "scheduled", first.reload.status
  end

  test "no customer service or scoped users, no token transfer, no stale calendar, no partial audit" do
    row = booked
    draft = edit(@day)
    next_day = @at.tomorrow.to_date.iso8601
    edits = { @day => @rest, next_day => @rest }
    proof = review_shift(draft, edits, [ row ])
    original = @taker.reload.schedule
    failure = ->(log) { raise ActiveRecord::RecordNotSaved if log.details["day"] == next_day }
    begin
      Log.set_callback(:create, :before, failure)
      assert_no_difference("history.count") { save_shift(draft, edits, proof) }
      assert_match(/未保存/, flash[:alert])
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_equal original, @taker.reload.schedule
    super_admin = create_authorized_admin!(username: "shift_super")
    sign_in super_admin
    assert_no_difference("history.count") { save_shift(draft, edits, proof) }
    assert_match(/已变化/, flash[:alert])
    other_draft = edit(@day)
    review_shift(other_draft, edits, [ row ], proof)
    save_shift(edit(next_day), { next_day => @rest })
    sign_in @admin
    assert_no_difference("history.count") { save_shift(draft, edits, proof) }
    assert_match(/已变化/, flash[:alert])
    grant = Setting.find_by!(key: "admin_user_access:#{@admin.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.last.id ]))
    assert_raises(TakerChange::Denied) do
      TakerScheduleChange.new(@admin, @taker).apply_batch!(key: @day, token: draft[:token], changes: edits, confirmation: proof)
    end
    [ @admin, @desk ].each do |actor|
      sign_in actor
      get schedule_admins_taker_path(@taker)
      assert_response :forbidden
      save_shift(draft, edits, proof)
      assert_response :forbidden
      assert_not_includes response.body, row.order_no
      get admins_operation_log_path(history.last)
      assert_response :not_found
    end
    assert_nil @taker.reload.schedule.dig("dates", @day)
  end

  test "cancelled and released holds are not still listed, other days and leave stay intact" do
    leave = { "status" => "approved", "start_at" => (@at + 2.days).iso8601, "end_at" => (@at + 2.days + 60.minutes).iso8601 }
    @taker.update!(profile: @taker.profile.merge("schedule" => @taker.schedule.merge("leaves" => [ leave ])))
    cancelled = hold(@a, @at)
    Appointments::Cancellation.request!(@a, cancelled.id, version: cancelled.lock_version, reason: "time")
    assert_equal "cancelled", cancelled.reload.status
    assert_equal "released", cancelled.assignment.dig("hold", "status")
    save_shift(edit(@weekly), { @weekly => @rest })
    assert_response :see_other
    assert_not history.sole.details.key?("affected")
    assert_equal [ leave ], @taker.reload.schedule["leaves"]
    assert_empty @taker.schedule["weekly"][@weekly]
  end

  test "a weekly edit checks later occurrences, including cross-day services with a date override" do
    @taker.update!(profile: { schedule: { weekly: (1..7).index_with { [ { start: "00:00", end: "24:00" } ] } } })
    row = booked(at: @at.change(hour: 22))
    second = booked(key: "later", at: @at.change(hour: 22) + 7.days)
    key = @at.tomorrow.to_date.iso8601
    save_shift(edit(key), { key => work(slot("00:00", "02:00")) })
    assert_response :see_other
    next_weekday = @at.tomorrow.to_date.cwday.to_s
    review_shift(edit(next_weekday), { next_weekday => @rest }, [ second ])
    assert_not_includes response.body, row.order_no
  end

  private

  def history = Log.where(action: "taker.schedule", target_type: "Taker", target_id: @taker.id).order(:id)
  def work(*slots) = { mode: "work", slots: slots }

  def slot(from, to, service = nil)
    { start: from, end: to, scope: service ? "only" : "all", service_ids: service ? [ service.id.to_s ] : [] }
  end

  def hold(session, at)
    record(session, "hold_#{at.to_i}", at: at, service_version: @service.lock_version, requested_taker_id: @taker.id)
  end

  def edit(key)
    get schedule_admins_taker_path(@taker, day: key)
    assert_response :ok
    { token: css_select("#shift_token").sole["value"], day: key }
  end

  def save_shift(draft, edits, proof = nil)
    path = update_schedule_admins_taker_path(@taker, q: "小林", page: 2, month: @at.to_date.beginning_of_month.iso8601)
    patch path, params: { shift: draft.merge(changes: edits.to_json, confirmation: proof) }
  end

  def review_shift(draft, edits, orders, proof = nil)
    assert_no_difference([ "history.count", "Notification.count" ]) { save_shift(draft, edits, proof) }
    assert_response :unprocessable_content
    assert_select "[data-affected-order]", count: orders.size
    orders.each { |row| assert_select "[data-affected-order] a[href=?]", admins_order_path(row), text: row.order_no }
    css_select("#shift_confirmation").sole["value"]
  end
end
