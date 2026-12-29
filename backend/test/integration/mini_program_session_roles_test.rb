require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class MiniProgramSessionRolesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentBenefits

  ROLE = "session/role"
  STAFF = "session/role/staff"
  USER = "session/role/user"
  Access = Appointments::InvitationAccess

  setup do
    prepare_appointments
    @program, @alternate = @apps
    @binding = UserApp.create!(app: @program, user: @worker, openid: SecureRandom.hex)
    @second_binding = UserApp.create!(app: @alternate, user: @worker, openid: SecureRandom.hex)
    @login = MiniProgramSession.issue!(@binding)
    @token = @login.fetch(:token)
    @device = issue(@binding)
    @second = issue(@second_binding)
    @buyer_token = issue(UserApp.for_app(@program).find_by!(user: @buyer))
  end

  test "a single switched device does not switch any other device or app and previous pages expire" do
    sessions = @binding.reload.sessions
    snapshot = @taker.attributes
    @capture = true
    original = read_role
    assert_equal [ "user", 1, true ], original.values_at("role", "status", "can_enter")
    first = switch(STAFF, original)
    assert_equal first, read_role
    returned = switch(USER, first)
    current = switch(STAFF, returned)
    assert_equal 4, [ original, first, returned, current ].pluck("role_version").uniq.size
    @capture = false
    assert_equal "user", read_role(token: @device)["role"]
    assert_equal "user", read_role(token: @second, app: @alternate)["role"]
    reject_switch(USER, first)
    reject_switch(STAFF, current)
    reject_switch(STAFF, original, token: @device)
    reject_switch(STAFF, original, token: @second, app: @alternate)
    assert_equal current, read_role
    other = switch(STAFF, read_role(token: @device), token: @device)
    assert_raises(MiniProgramRole::Changed) { staff_session(current, token: @device).transaction { flunk } }
    assert_raises(MiniProgramRole::Changed) { staff_session(first).transaction { flunk } }
    assert_not_equal current["role_version"], other["role_version"]
    assert_equal sessions, @binding.reload.sessions
    assert_equal 2, @binding.role_sessions.size
    assert_empty @second_binding.reload.role_sessions
    assert_equal snapshot, @taker.reload.attributes
    assert_empty Order.all
  end

  test "only active or resting approved people can enter and loss of eligibility never blocks personal access" do
    [ 0, 2, 3 ].each do |status|
      @taker.update!(status: status)
      state = read_role
      assert_equal [ "user", false, status ], state.values_at("role", "can_enter", "status")
      reject_switch(STAFF, state, status: :forbidden)
    end
    @taker.update!(status: 4)
    @capture = true
    staff = switch(STAFF, read_role)
    assert_equal [ "staff", true, 4 ], staff.values_at("role", "can_enter", "status")
    @capture = false
    @taker.update!(status: 1)
    assert_equal staff["role_version"], read_role["role_version"]
    @taker.update!(status: 3)
    assert_raises(MiniProgramRole::Changed) { staff_session(staff).transaction { flunk } }
    state = read_role
    assert_equal "user", state["role"]
    buyer_page("appointments", state)
    @taker.update!(status: 1)
    restored = read_role
    assert_equal "user", restored["role"]
    reject_switch(USER, staff)
    reject_switch(STAFF, state)
    fresh = switch(STAFF, restored)
    assert_not_equal staff, fresh
    @taker.update!(deleted_at: Time.current)
    assert_nil read_role["status"]
    @taker.update!(deleted_at: nil)
    assert_equal "user", read_role["role"]
    @taker.update!(user: @other)
    assert_nil read_role["status"]
    reject_switch(STAFF, read_role, status: :forbidden)
    @taker.update!(user: @worker)
    assert_raises(MiniProgramRole::Changed) { staff_session(fresh).transaction { flunk } }
  end

  test "application and purchase checks require the original user role even when the worker is the same person" do
    original = read_role
    buyer_page("staff/application", original)
    staff = switch(STAFF, original)
    [ staff, original, nil ].each do |snapshot|
      %w[staff/application membership/benefits?area_id=1 coupons/1 pass_cards/1].each do |path|
        buyer_page(path, snapshot, status: :conflict)
      end
      %w[staff/application/resubmit staff/application/skill membership_purchases/1/payment/query pass_purchases/1/payment/query].each do |path|
        post route(path), params: {}, as: :json, headers: auth(@token, snapshot)
        assert_response :conflict
        assert_equal "role_changed", response.parsed_body["code"]
      end
    end
    current = switch(USER, staff)
    buyer_page("staff/application", original, status: :conflict)
    buyer_page("staff/application", current)
    buyer_page("staff/application", token: @device)
  end

  test "a worker cannot use buyer materials, saved documents, directories or favorites until switching back" do
    original = read_role
    staff = switch(STAFF, original)
    paths = %w[patients/archived patients/1/documents appointments/261229111122/materials/review people people/favorites services/favorites]
    paths.each { |path| buyer_page(path, staff, status: :conflict) }
    %w[patients/1/archive patients/1/documents appointments/261229111122/materials/consent services/1/favorite].each do |path|
      post route(path), params: {}, as: :json, headers: auth(@token, staff)
      assert_response :conflict
      assert_equal "role_changed", response.parsed_body["code"]
    end
    returned = switch(USER, staff)
    buyer_page("patients/archived", original, status: :conflict)
    buyer_page("patients/archived", returned)
    buyer_page("patients/archived", token: @device)
  end

  test "neither staff nor old user requests may use personal appointments or patients, while common reads remain valid" do
    original = read_role
    buyer_page("appointments")
    buyer_page("patients", original)
    staff = switch(STAFF, original)
    [ "appointments", "patients" ].each do |action|
      [ nil, original, staff ].each { |state| buyer_page(action, state, status: :conflict) }
      buyer_page(action, token: @device)
    end
    buyer_page("me")
    buyer_page("staff/profile")
    post route("appointments/options"), params: {}, headers: auth(@token, original), as: :json
    assert_response :conflict
    assert_equal "role_changed", response.parsed_body["code"]
    returned = switch(USER, staff)
    [ "appointments", "patients" ].each do |action|
      [ nil, original, staff ].each { |state| buyer_page(action, state, status: :conflict) }
      buyer_page(action, returned)
    end
    other_device = read_role(token: @device)
    buyer_page("appointments", other_device, status: :conflict)
    buyer = MiniProgramRole::BuyerSession.new(app: @program, token: @token, role_version: returned["role_version"])
    buyer.transaction { |account| assert_equal @worker, account }
    switch(STAFF, returned)
    assert_raises(MiniProgramRole::Changed) { buyer.transaction { flunk } }
    assert_empty Order.all
  end

  test "eligibility alone and a proof used after the session block grant no order access" do
    order = invite
    round = { id: order.id, attempt: order.assignment.fetch("attempt_no") }
    bare = Patients::Session.new(app: @program, token: @token)
    assert_raises(Patients::Denied) { Access.read(bare, **round) }
    original = read_role
    assert_raises(MiniProgramRole::Changed) { Access.read(staff_session(original), **round) }
    state = switch(STAFF, original)
    session = staff_session(state)
    assert_raises(Patients::Denied) { Access.read(bare, **round) }
    previous = session.transaction do |worker, proof|
      assert_equal worker.id, proof.user_id
      assert Access.verified?(proof, @taker)
      proof
    end
    assert_not Access.verified?(previous, @taker)
    assert_equal "王＊＊", Access.read(session, **round)[:patient]
    @taker.update!(status: 4)
    assert_raises(Patients::Denied) { Access.read(session, **round) }
    @taker.update!(status: 1)
    Appointments::Dispatch.respond!(session, **round, version: order.lock_version, answer: :accept)
    assert_equal "accepted", order.reload.assignment["status"]
    @taker.update!(status: 4)
    assert_equal @patient.name, Access.assigned(session, **round)[:patient]
    user = switch(USER, state)
    assert_raises(MiniProgramRole::Changed) { Access.assigned(session, **round) }
    fresh = switch(STAFF, user)
    assert_raises(MiniProgramRole::Changed) { Access.assigned(session, **round) }
    assert_equal @patient.name, Access.assigned(staff_session(fresh), **round)[:patient]
    assert_raises(Patients::Denied) { Access.assigned(staff_session(fresh), **round.merge(attempt: "old")) }
  end

  test "app suspension invalidates staff only there and binding or account recovery requires a fresh login" do
    first = switch(STAFF, read_role)
    other = switch(STAFF, read_role(app: @alternate, token: @second), app: @alternate, token: @second)
    @program.update!(status: "disabled")
    request_role(ROLE, nil, status: :forbidden)
    @program.update!(status: "active")
    assert_equal "user", read_role["role"]
    assert_equal other, read_role(app: @alternate, token: @second)
    reject_switch(USER, first)
    switch(STAFF, read_role)
    @binding.reload.update!(status: "disabled")
    request_role(ROLE, nil, status: :forbidden)
    @binding.update!(status: "active")
    assert_empty @binding.reload.role_sessions
    request_role(ROLE, nil, status: :unauthorized)
    @token = issue(@binding)
    assert_equal "user", read_role["role"]
    switch(STAFF, read_role)
    @worker.update!(status: "disabled")
    request_role(ROLE, nil, status: :forbidden)
    @worker.update!(status: "active")
    request_role(ROLE, nil, status: :unauthorized)
    request_role(ROLE, nil, app: @alternate, token: @second, status: :unauthorized)
    assert_equal "user", read_role(token: issue(@binding))["role"]
  end

  test "logout receipt and expiry prune only the matching roles while a new login stays personal" do
    switch(STAFF, read_role)
    other = switch(STAFF, read_role(token: @device), token: @device)
    delete route("session"), headers: auth(@login.fetch(:logout_token))
    assert_response :no_content
    request_role(ROLE, nil, status: :unauthorized)
    assert_equal other, read_role(token: @device)
    assert_equal 1, @binding.reload.role_sessions.size
    travel 1.day
    fresh_token = issue(@binding)
    assert_equal "user", read_role(token: fresh_token)["role"]
    travel 29.days + 1.minute
    request_role(ROLE, nil, token: @device, status: :unauthorized)
    MiniProgramSession.prune_expired!
    assert_empty @binding.reload.role_sessions
    assert_equal 1, @binding.sessions.size
    assert_equal "user", read_role(token: fresh_token)["role"]
  end

  test "strict role reads and writes reject overrides, wrong entries and demo submissions" do
    old = ENV["STARTER_DEMO_MODE"]
    request_role(ROLE, nil, token: nil, status: :unauthorized)
    request_role(ROLE, nil, app: @alternate, status: :unauthorized)
    @capture = true
    state = read_role(token: @buyer_token)
    @capture = false
    assert_nil state["status"]
    reject_switch(STAFF, state, token: @buyer_token, status: :forbidden)
    state = read_role
    body = state.slice("role_version")
    get route("#{ROLE}?role=staff"), headers: auth(@token)
    assert_response :bad_request
    [ nil, {}, [ body ], *[ 0, true, "F" * 64, "1" * 63, "1" * 65, [], {} ].map { |v| { role_version: v } },
      *%w[role user_id appid staff staff_id taker_id version can_enter].map { |k| body.merge(k => true) } ].each do |input|
      assert_equal "invalid_role_request", request_role(STAFF, input, status: :bad_request)["code"]
    end
    post route(STAFF), headers: auth(@token), params: body
    assert_response :bad_request
    post route("#{STAFF}?r=1"), params: body, headers: auth(@token), as: :json
    assert_response :bad_request
    post route(STAFF), params: body.to_json.sub("{", '{"role_version":"x",'), headers: auth(@token).merge("CONTENT_TYPE" => "application/json")
    assert_response :bad_request
    ENV["STARTER_DEMO_MODE"] = "1"
    assert_equal "demo_submission_blocked", request_role(STAFF, body, status: :unprocessable_content)["code"]
    assert_equal state, read_role
    assert_empty @binding.reload.role_sessions
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "failed persistence rolls back the role and preserves the previous page version" do
    original = read_role
    failure = ->(row) { raise ActiveRecord::RecordInvalid, row if row.saved_change_to_role_sessions? }
    begin
      UserApp.set_callback(:update, :after, failure)
      result = request_role(STAFF, original.slice("role_version"), status: :conflict)
      assert_equal "role_unavailable", result["code"]
    ensure
      UserApp.skip_callback(:update, :after, failure)
    end
    assert_equal original, read_role
    assert_empty @binding.reload.role_sessions
    switch(STAFF, original)
  end

  private

  def invite
    @service.update!(rules: @service.rules.merge("required_documents" => []))
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    intake = Appointments::Intake.new(@a)
    args = { key: "staff", values: @values.merge(service_version: @service.lock_version, requested_taker_id: @taker.id) }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
    row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@a).cover!(row.id, ticket: ticket)
    Appointments::Dispatch.direct!(row.id)
    row.reload
  end

  def issue(identity) = MiniProgramSession.issue!(identity).fetch(:token)
  def route(action, app = @program) = "/api/apps/wechat/#{app.appid}/#{action}"

  def auth(token, state = nil)
    headers = token ? { "Authorization" => "Bearer #{token}" } : {}
    headers["X-Role-Version"] = state.fetch("role_version") if state
    headers
  end

  def staff_session(state, token: @token)
    MiniProgramRole::StaffSession.new(app: @program, token: token, role_version: state["role_version"])
  end

  def buyer_page(action, state = nil, token: @token, status: :ok)
    get route(action), headers: auth(token, state)
    assert_response status
    assert_equal "role_changed", response.parsed_body["code"] if status == :conflict
  end

  def request_role(action, body, token: @token, app: @program, status: :ok)
    if action == ROLE
      get route(action, app), headers: auth(token)
    else
      post route(action, app), params: body, as: :json, headers: auth(token)
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/openid|identity_id|user_id|taker_id|session_digest|staff_epoch|revision|SPECIMEN|TEST-ONLY|phone|nickname|Bearer/, response.body)
    result = response.parsed_body
    if status == :ok
      assert_equal %w[can_enter role role_version status], result.keys.sort
      assert_match(/\A[0-9a-f]{64}\z/, result["role_version"])
      assert_equal [ 1, 4 ].include?(result["status"]), result["can_enter"]
      assert_includes %w[staff user], result["role"]
    end
    result
  end

  def read_role(**options)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) { request_role(ROLE, nil, **options) }
  end

  def switch(target, state, **options)
    result = request_role(target, state.slice("role_version"), **options)
    assert_equal target.split("/").last, result["role"]
    assert_not_equal state["role_version"], result["role_version"]
    assert_equal "[FILTERED]", request.filtered_parameters["role_version"]
    result
  end

  def reject_switch(target, state, status: :conflict, **options)
    result = request_role(target, state.slice("role_version"), status: status, **options)
    assert_equal status == :forbidden ? "staff_unavailable" : "role_changed", result["code"]
  end
end
