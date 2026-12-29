require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class MiniProgramStaffLeavesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentBenefits

  Leave = Appointments::Leave
  Access = Appointments::InvitationAccess
  Change = Appointments::Change
  LIST = "staff/leaves"
  PREVIEW = "staff/leaves/preview"
  STATUS = "staff/availability"
  WHY = "陪家人复诊"

  setup do
    prepare_appointments
    @program = @apps.first
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    @binding = UserApp.create!(app: @program, user: @worker, openid: SecureRandom.hex)
    @token, @role = enter(@binding)
    @session = MiniProgramRole::StaffSession.new(app: @program, token: @token, role_version: @role)
    @period = period(@at, @at + 1.hour)
  end

  test "only public overlap facts, no reservation on preview, explicit filing and withdrawal" do
    order = booking
    original = order.attributes
    quote = nil
    assert_no_queries_match(/\A\s*(?:UPDATE|INSERT|DELETE)\b/i) do
      assert_empty api(LIST)["items"]
      quote = api(PREVIEW, @period)
      assert_equal quote, api(PREVIEW, @period)
      assert_equal [ { "at" => @period[:start_at], "kind" => "accepted" } ], quote["items"]
      assert_empty api(PREVIEW, period(@at + 1.hour, @at + 2.hours))["items"]
    end
    row = api(LIST, filing(quote))
    %w[reason key confirmation].each { |field| assert_equal "[FILTERED]", request.filtered_parameters[field] }
    assert_equal [ "pending", 1, WHY, 1, nil ], row.values_at("status", "version", "reason", "pending_orders", "opinion")
    assert_equal [ row ], api(LIST)["items"]
    api(LIST, filing(quote), status: :conflict)
    api(LIST, filing(api(PREVIEW, @period)).merge(key: "second"), status: :conflict)
    assert_equal original, order.reload.attributes
    assert_equal "该时段请假", commitments.conflict(@at, @at + 1.hour)
    api(withdraw_path(row), { version: 2 }, status: :conflict)
    withdrawn = api(withdraw_path(row), { version: 1 })
    assert_equal row.merge("version" => 2, "status" => "withdrawn"), withdrawn
    assert_nil commitments.conflict(@at, @at + 1.hour)
    api(withdraw_path(row), { version: 2 }, status: :conflict)
    api(LIST, filing(api(PREVIEW, @period)), status: :conflict)
    assert_equal [ withdrawn ], api(LIST)["items"]
    assert_equal original, order.reload.attributes
  end

  test "active approved can be withdrawn, rejected and ended cannot" do
    row = api(LIST, filing(api(PREVIEW, @period)))
    review(row, "approved")
    current = api(LIST)["items"].sole
    assert_equal [ "approved", "时间已核实" ], current.values_at("status", "opinion")
    api(withdraw_path(current), { version: 1 }, status: :conflict)
    assert_equal "withdrawn", api(withdraw_path(current), { version: 2 })["status"]
    second = api(LIST, filing(api(PREVIEW, @period)).merge(key: "feb"))
    review(second, "rejected")
    assert_equal "rejected", api(LIST)["items"].last["status"]
    api(withdraw_path(second), { version: 2 }, status: :conflict)
    third = api(LIST, filing(api(PREVIEW, @period)).merge(key: "mar"))
    travel_to(@at + 1.hour) do
      assert_equal "ended", api(LIST)["items"].last["status"]
      api(withdraw_path(third), { version: 1 }, status: :conflict)
      api(PREVIEW, @period, status: :conflict)
    end
  end

  test "withdrawing after a desk releases an accepted order does not reverse that decision" do
    order = booking
    row = api(LIST, filing(api(PREVIEW, @period)))
    review(row, "approve", order_id: order.id, order_version: order.lock_version)
    assert_nil order.reload.taker_id
    changed = api(LIST)["items"].sole
    assert_equal [ 0, 2 ], changed.values_at("pending_orders", "version")
    api(withdraw_path(row), { version: 1 }, status: :conflict)
    saved = order.attributes
    api(withdraw_path(row), { version: 2 })
    assert_equal saved, order.reload.attributes
  end

  test "moved time, version or round invalidate the preview even with identical public facts" do
    order = booking
    quote = api(PREVIEW, @period)
    api(LIST, filing(quote).merge(end_at: (@at + 2.hours).utc.iso8601(3)), status: :conflict)
    order.update!(details: order.details.merge("memo" => "稍后核实"))
    updated = api(PREVIEW, @period)
    assert_equal quote["items"], updated["items"]
    assert_not_equal quote["confirmation"], updated["confirmation"]
    api(LIST, filing(quote), status: :conflict)
    order.update_columns(details: order.details.merge("assignment" => order.assignment.merge("attempt_no" => "000000000001")))
    api(LIST, filing(updated), status: :conflict)
    assert_empty api(LIST)["items"]
  end

  test "roles are bound to the current login, account, application and worker epoch" do
    quote = api(PREVIEW, @period)
    snapshot = api(STATUS)
    device, role = enter(@binding)
    alt = @apps.last
    other, other_role = enter(UserApp.create!(app: alt, user: @worker, openid: SecureRandom.hex))
    api(LIST, token: device, status: :conflict)
    api(STATUS, token: other, app: alt, status: :conflict)
    api(LIST, filing(quote), token: device, role: role, status: :conflict)
    api(LIST, filing(quote), token: other, app: alt, role: other_role, status: :conflict)
    api(STATUS, snapshot.merge("status" => 4), token: other, app: alt, role: other_role, status: :conflict)
    api(STATUS, role: nil, status: :conflict)
    api(LIST, token: nil, status: :unauthorized)
    api(STATUS, role: "a" * 64, status: :conflict)
    @taker.update!(status: 3)
    api(LIST, filing(quote), status: :conflict)
    @taker.update!(status: 1)
    api(STATUS, snapshot.merge("status" => 4), status: :conflict)
    assert_nil @taker.reload.schedule["leaves"]
    assert_equal 1, @taker.status
  end

  test "another worker cannot read or withdraw a leave, or apply or read the exit" do
    order = booking
    quote = api(PREVIEW, @period)
    row = api(LIST, filing(quote))
    path = exit_path(order)
    Taker.create!(area: @area, user: @other, name: "韩宁", nickname: "小韩", status: 1, phone: "13000000999")
    token, role = enter(UserApp.for_app(@program).find_by!(user: @other))
    actor = { token: token, role: role }
    assert_empty api(LIST, **actor)["items"]
    api(withdraw_path(row), { version: 1 }, **actor, status: :not_found)
    api(LIST, filing(quote), **actor, status: :conflict)
    body = { version: order.lock_version, reason: WHY }
    api(path, body, **actor, status: :not_found)
    api(path, body)
    api("#{path}_result", **actor, status: :not_found)
    @taker.update!(user: nil)
    api(LIST, status: :conflict)
  end

  test "resting suspends pending invitations but does not withdraw them or erase schedules" do
    order = booking(accepted: false)
    attrs = order.attributes
    path = exit_path(order)
    api(path, { version: order.lock_version, reason: WHY }, status: :not_found)
    assert_equal "invited", api(PREVIEW, @period)["items"].sole["kind"]
    original = @taker.reload.attributes.except("status", "updated_at")
    freeze_time do
      state = api(STATUS)
      api(STATUS, state, status: :conflict)
      off = api(STATUS, state.merge("status" => 4))
      assert_equal 4, @taker.reload.status
      assert_equal original, @taker.attributes.except("status", "updated_at")
      assert_raises(Patients::Denied) { Access.read(@session, id: order.id, attempt: order.assignment["attempt_no"]) }
      assert_equal attrs, order.reload.attributes
      on = api(STATUS, off.merge("status" => 1))
      assert_equal 1, on["status"]
      assert_not_equal state["version"], on["version"]
      api(STATUS, state.merge("status" => 4), status: :conflict)
      assert Access.read(@session, id: order.id, attempt: order.assignment["attempt_no"])
      assert_equal [ [ 1, 4 ], [ 4, 1 ] ], Log.where(action: "taker.availability", actor_id: @worker.id).order(:id)
        .pluck(:details).map { |entry| entry.values_at("before_status", "after_status") }
    end
  end

  test "resting keeps accepted responsibilities until approval and only original round outcome may be read" do
    order = booking
    path = exit_path(order)
    body = { version: order.lock_version, reason: WHY }
    api(STATUS, api(STATUS).merge("status" => 4))
    assert Access.assigned(@session, id: order.id, attempt: order.assignment["attempt_no"])
    api("#{path}_result", status: :not_found)
    api(path.sub(order.assignment["attempt_no"], "000000000000"), body, status: :not_found)
    api(path, body.merge(version: order.lock_version - 1), status: :conflict)
    pending = api(path, body)
    assert_equal "[FILTERED]", request.filtered_parameters["reason"]
    assert_equal [ "pending", order.lock_version + 1 ], pending.values_at("status", "version")
    assert_equal pending.except("version"), api("#{path}_result")
    assert_equal @taker.id, order.reload.taker_id
    api(path, body, status: :conflict)
    api(path, body.merge(version: order.lock_version), status: :conflict)
    Change.resolve!(desk, order.id, version: order.lock_version, operation: "reject", note: "已协调继续")
    assert_equal [ "rejected", "已协调继续" ], api("#{path}_result").values_at("status", "opinion")
    api(path, body.merge(version: order.reload.lock_version))
    Change.resolve!(desk, order.id, version: order.reload.lock_version, operation: "approve", note: "等待重新安排")
    assert_nil order.reload.taker_id
    assert_equal pending.except("version").merge("status" => "approved", "opinion" => "等待重新安排"), api("#{path}_result")
  end

  test "started service is previewed but never exited" do
    order = booking
    order.update!(status: "in_service", details: order.details.merge("fulfillment" => { "started_at" => @at.iso8601 }))
    snapshot = order.attributes
    assert_equal "serving", api(PREVIEW, @period)["items"].sole["kind"]
    api(exit_path(order), { version: order.lock_version, reason: WHY }, status: :conflict)
    assert_equal snapshot, order.reload.attributes
  end

  test "strict JSON, no hidden order or person overrides and no demo writes" do
    prior = ENV["STARTER_DEMO_MODE"]
    state = api(STATUS)
    quote = api(PREVIEW, @period)
    api("#{LIST}?id=1", status: :bad_request)
    api(PREVIEW, @period.merge(person_id: 1), status: :bad_request)
    api(PREVIEW, @period.merge(start_at: "2027-02-31T10:30:00.000Z"), status: :bad_request)
    api(PREVIEW, @period.merge(end_at: @period[:start_at]), status: :bad_request)
    api(LIST, filing(quote).merge(reason: "请拨 130-0000-1234"), status: :bad_request)
    api(LIST, filing(quote).merge(key: "  "), status: :bad_request)
    api(LIST, filing(quote).merge(items: []), status: :bad_request)
    api(STATUS, '{"status":1,"status":4,"version":"' + state["version"] + '"}', status: :bad_request)
    [ 4.0, "1", 0, 2, 3, false, nil ].each do |target|
      api(STATUS, state.merge("status" => target), status: :bad_request)
    end
    api("staff/leaves/123/withdraw", { version: 1 }, status: :not_found)
    api("#{LIST}/123456789012/withdraw", { version: 9_007_199_254_740_992 }, status: :bad_request)
    ENV["STARTER_DEMO_MODE"] = "1"
    api(STATUS, state.merge("status" => 4), status: :unprocessable_content)
    api(LIST, filing(quote), status: :unprocessable_content)
    assert_equal state, api(STATUS)
    assert_empty api(LIST)["items"]
  ensure
    ENV["STARTER_DEMO_MODE"] = prior
  end

  test "audit failures roll back the preference, leave, exit and withdrawal" do
    order = booking
    state = api(STATUS)
    fail_log("taker.availability") { api(STATUS, state.merge("status" => 4), status: :conflict) }
    assert_equal state, api(STATUS)
    quote = api(PREVIEW, @period)
    fail_log("taker.leave_requested") { api(LIST, filing(quote), status: :conflict) }
    assert_empty api(LIST)["items"]
    row = api(LIST, filing(quote))
    fail_log("taker.leave_withdrawn") { api(withdraw_path(row), { version: 1 }, status: :conflict) }
    assert_equal row, api(LIST)["items"].sole
    attrs = order.attributes
    fail_log("appointment.exit_requested") do
      api(exit_path(order), { reason: WHY, version: order.lock_version }, status: :conflict)
    end
    assert_equal attrs, order.reload.attributes
  end

  test "an old role cannot submit even after returning to the same worker" do
    quote = api(PREVIEW, @period)
    headers = { "Authorization" => "Bearer #{@token}" }
    post route(@program, "session/role/user"), params: { role_version: @role }, headers: headers, as: :json
    assert_response :ok
    buyer = response.parsed_body["role_version"]
    api(LIST, role: buyer, status: :conflict)
    post route(@program, "session/role/staff"), params: { role_version: buyer }, headers: headers, as: :json
    assert_response :ok
    current = response.parsed_body["role_version"]
    api(LIST, filing(quote), status: :conflict)
    api(LIST, filing(quote), role: current, status: :conflict)
    assert_empty api(LIST, role: current)["items"]
  end

  test "invalid historic leaves cannot invent an empty diary or permit writes" do
    row = api(LIST, filing(api(PREVIEW, @period)))
    stored = @taker.reload.schedule.fetch("leaves").sole
    [ [ stored, stored ], [ stored.merge("history" => nil) ], [ nil ], {} ].each do |broken|
      profile = @taker.profile.merge("schedule" => @taker.schedule.merge("leaves" => broken))
      @taker.update_columns(profile: profile)
      api(LIST, status: :conflict)
      api(PREVIEW, @period, status: :conflict)
      api(withdraw_path(row), { version: 1 }, status: :conflict)
      assert_equal profile, @taker.reload.profile
    end
  end

  private

  def route(app, path) = "/api/apps/wechat/#{app.appid}/#{path}"
  def period(first, last) = { start_at: first.getutc.iso8601(3), end_at: last.getutc.iso8601(3) }
  def filing(quote) = @period.merge(key: "leave-winter", reason: WHY, confirmation: quote["confirmation"])
  def withdraw_path(row) = "#{LIST}/#{row['no']}/withdraw"
  def exit_path(order) = "staff/appointments/#{order.order_no}/#{order.assignment['attempt_no']}/exit"
  def desk = @desk ||= create_authorized_admin!(username: "staff_leave_desk", role: "customer_service")
  def commitments = TakerCommitments.new(@taker.reload, settings: @settings.settings, campus: @hospital.id, orders: [])

  def enter(identity)
    token = MiniProgramSession.issue!(identity).fetch(:token)
    headers = { "Authorization" => "Bearer #{token}" }
    get route(identity.app, "session/role"), headers: headers
    assert_response :ok
    post route(identity.app, "session/role/staff"), params: response.parsed_body.slice("role_version"), headers: headers, as: :json
    assert_response :ok
    [ token, response.parsed_body.fetch("role_version") ]
  end

  def api(path, data = nil, status: :ok, token: @token, role: @role, app: @program)
    headers = { "Authorization" => ("Bearer #{token}" if token), "X-Role-Version" => role }.compact
    if data
      body = data.is_a?(String) ? data : data.to_json
      post route(app, path), params: body, headers: headers.merge("Content-Type" => "application/json")
    else
      get route(app, path), headers: headers
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/taker_id|actor_id|user_id|order_id|patient|worker_id|token|phone|openid|林春风|王明华|13900000222|SPECIMEN/, response.body)
    response.parsed_body if status == :ok
  end

  def review(row, operation, **options)
    Leave.review!(desk, person_id: @taker.id, no: row.fetch("no"), version: row.fetch("version"),
      operation: operation, note: "时间已核实", **options)
  end

  def booking(accepted: true)
    intake = Appointments::Intake.new(@a)
    args = { key: "winter", values: @values.merge(requested_taker_id: @taker.id) }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
    row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@a).cover!(row.id, ticket: ticket)
    Appointments::Dispatch.direct!(row.id)
    row.reload
    if accepted
      Appointments::Dispatch.respond!(@session, id: row.id, version: row.lock_version, attempt: row.assignment["attempt_no"], answer: :accept)
    end
    row.reload
  end

  def fail_log(action)
    failure = ->(log) { raise ActiveRecord::RecordInvalid, log if log.action == action }
    Log.set_callback(:create, :before, failure)
    yield
  ensure
    Log.skip_callback(:create, :before, failure)
  end
end
