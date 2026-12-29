require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentOvertimesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService

  setup do
    @auth = headers_for(@buyer, @apps.first)
  end

  test "a buyer sees rounded terms before proposing and can never sign for the worker" do
    serving
    original = @row.reload.lock_version
    proof = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      state = request_overtime("read")
      assert_equal [ nil, nil, false, nil ], state.values_at("from", "plan", "approved", "confirmation")
      assert_equal stamp(@at + 250.minutes), state["expected_end"]
      request_overtime("preview", { version: original, minutes: 20 })
    end
    assert_equal [ 60, 60, 5000, 1, 5000 ], proof["plan"].values_at("minutes", "unit_minutes", "unit_cents", "units", "payable")
    assert_equal [ stamp(@at + 250.minutes), stamp(@at + 310.minutes) ], proof["plan"].values_at("start_at", "end_at")
    input = selected(proof)
    request_overtime("proposal", input.merge(minutes: 20), status: :conflict)
    request_overtime("proposal", input.merge(payable: 100), status: :conflict)
    request_overtime("proposal", input.merge(confirmation: "0" * 64), status: :conflict)
    assert_equal original, version
    proposal = request_overtime("proposal", input)
    assert_equal [ "buyer", false, proof["plan"] ], proposal.values_at("from", "approved", "plan")
    assert_equal proposal, request_overtime("read")
    refute_equal proof["confirmation"], proposal["confirmation"]
    request_overtime("proposal", input, status: :conflict)
    request_overtime("preview", { version: version, minutes: 30 }, status: :conflict)
    request_overtime("response", selected(proposal).merge(decision: "agree"), status: :conflict)
    request_overtime("purchase", selected(proposal), status: :conflict)
    assert_equal 1, Log.where(action: "appointment.extra_proposed").count
    assert_empty ledger.rows
    assert_equal @at + 250.minutes, ledger.expected_end
    closed = request_overtime("response", selected(proposal).merge(decision: "decline"))
    assert_equal [ nil, false, nil ], closed.values_at("plan", "approved", "confirmation")
    request_overtime("response", selected(proposal).merge(decision: "decline"), status: :conflict)
    assert_equal 1, Log.where(action: "appointment.extra_declined").count
    assert_empty ledger.rows
  end

  test "original terms survive a new rate and only receipt verification adds purchased time" do
    serving(cash: true)
    original = @row.reload.attributes.slice("paid", "payment_no", "checkout", "snapshot", "payment")
    @service.update!(price: 42_000, duration: 150, rules: @service.rules.except("overtime"))
    approved = agreed_offer
    assert_equal [ "buyer", true ], approved.values_at("from", "approved")
    assert_equal 5000, approved.dig("plan", "payable")
    input = selected(approved)
    request_overtime("purchase", input.merge(payable: 5001), status: :conflict)
    request_overtime("purchase", input.merge(minutes: 120), status: :conflict)
    assert_empty ledger.rows
    result = request_overtime("purchase", input)
    extra = ledger.rows.sole
    assert_equal [ extra.order_no, extra.lock_version, 60, 5000, stamp(extra.expires_at) ],
      result.values_at("segment_number", "segment_version", "minutes", "amount_due", "expires_at")
    assert_equal [ "pending_payment", "unpaid", nil ], extra.values_at("status", "payment_status", "payment_no")
    assert_equal stamp(@at + 250.minutes), request_overtime("read")["expected_end"]
    assert_equal @at + 310.minutes, calendar[:extended_until]
    request_overtime("purchase", input, status: :conflict)
    request_overtime("preview", { version: version, minutes: 20 }, status: :conflict)
    assert_equal extra.id, ledger.rows.sole.id
    assert_equal 1, Log.where(action: "appointment.extra_reserved").count
    get root_path + "/supplements/#{extra.order_no}", headers: @auth
    assert_response :success
    assert_equal [ extra.lock_version, extra.order_no, 5000, false ], response.parsed_body.values_at("version", "number", "amount_due", "counted")
    settle(extra, setup: false)
    assert_equal stamp(@at + 310.minutes), request_overtime("read")["expected_end"]
    assert_equal stamp(@at + 310.minutes), quote(5).dig("plan", "start_at")
    assert_equal "scheduled", extra.reload.status
    assert_equal original, @row.reload.attributes.slice(*original.keys)
    assert_equal 1, Log.where(action: "appointment.extra_paid").count
  end

  test "a worker proposal is visible but only explicit buyer consent produces an agreed proposal" do
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 1, unit_cents: 100 }))
    serving
    worker_offer(20)
    current = request_overtime("read")
    assert_equal [ "worker", false ], current.values_at("from", "approved")
    assert_equal [ 20, 2000 ], current["plan"].values_at("minutes", "payable")
    input = selected(current).merge(decision: "agree")
    request_overtime("response", input.merge(payable: 2200), status: :conflict)
    request_overtime("purchase", selected(current), status: :conflict)
    approved = request_overtime("response", input)
    assert approved["approved"]
    refute_equal current["confirmation"], approved["confirmation"]
    assert_equal current["plan"], approved["plan"]
    assert_empty ledger.rows
    request_overtime("response", input, status: :conflict)
    request_overtime("purchase", selected(approved).merge(confirmation: current["confirmation"]), status: :conflict)
    closed = request_overtime("response", selected(approved).merge(decision: "decline"))
    assert_nil closed["plan"]
    request_overtime("purchase", selected(approved), status: :conflict)
    assert_empty ledger.rows
    worker_offer(20)
    after = request_overtime("read")
    refute_equal current["confirmation"], after["confirmation"]
    request_overtime("response", selected(after).merge(decision: "decline"))
    assert_empty ledger.rows
  end

  test "only the current buyer uses an app specific confirmation, not the worker, a stranger or a prior credential" do
    serving
    other = headers_for(@other, @apps.first)
    second = headers_for(@buyer, @apps.last)
    worker = headers_for(@worker, @apps.last)
    proof = quote
    request_overtime("read", headers: {}, status: :unauthorized)
    request_overtime("read", app: @apps.last, status: :unauthorized)
    request_overtime("read", headers: other, status: :not_found)
    request_overtime("proposal", selected(proof), headers: other, status: :not_found)
    as_worker do
      request_overtime("read", headers: worker, app: @apps.last, status: :not_found)
      request_overtime("proposal", selected(proof), headers: worker, app: @apps.last, status: :not_found)
    end
    request_overtime("proposal", selected(proof), app: @apps.last, headers: second, status: :conflict)
    second_preview = request_overtime("preview", { version: version, minutes: 60 }, app: @apps.last, headers: second)
    assert_equal proof["plan"], second_preview["plan"]
    refute_equal proof["confirmation"], second_preview["confirmation"]
    current = request_overtime("proposal", selected(second_preview), app: @apps.last, headers: second)
    request_overtime("response", selected(current).merge(decision: "decline"), status: :conflict)
    own = request_overtime("read")
    refute_equal current["confirmation"], own["confirmation"]
    @identity.update!(sessions: {})
    request_overtime("response", selected(own).merge(decision: "decline"), status: :unauthorized)
    @buyer.update!(status: "disabled")
    request_overtime("read", app: @apps.last, headers: second, status: :forbidden)
    assert_empty ledger.rows
  end

  test "a stale version or a confirmation for another original does not create an offer" do
    @row = booked
    request_overtime("read", status: :conflict)
    request_overtime("preview", { version: version, minutes: 60 }, status: :conflict)
    begin_service
    proof = quote
    @row.reload.update!(details: @row.details.merge("customer_checked" => true))
    request_overtime("proposal", selected(proof), status: :conflict)
    request_overtime("proposal", selected(proof).merge(version: version), status: :conflict)
    request_overtime("proposal", selected(proof), number: BusinessNumber.generate, status: :not_found)
    assert_nil @row.reload.details["overtime_offer"]
    assert_empty ledger.rows
  end

  test "an extension only calendar conflict does not mark the existing service" do
    @row = booked
    booked(key: "neighbor", at: @at + 315.minutes)
    begin_service
    initial = version
    request_overtime("preview", { version: initial, minutes: 60 }, status: :conflict)
    assert_equal "overtime_unavailable", response.parsed_body["code"]
    assert_equal initial, version
    refute @row.details["overtime_problem"]
    assert_empty ledger.rows
    assert_empty Log.where(action: "appointment.extra_problem")
  end

  test "a missing original overtime rule cannot be replaced by a newly published price" do
    @service.update!(rules: @service.rules.except("overtime"))
    serving
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 1, unit_cents: 100 }))
    request_overtime("preview", { version: version, minutes: 20 }, status: :conflict)
    assert_nil @row.reload.details["overtime_offer"]
    assert_empty ledger.rows
  end

  test "the original conflict is durable once, and resolving it allows a fresh proposal" do
    serving
    prior = version
    @taker.update!(audit: { blocked_service_ids: [ @service.id ] })
    2.times do
      request_overtime("preview", { version: version, minutes: 60 }, status: :conflict)
      assert_equal "overtime_review", response.parsed_body["code"]
      assert_equal %w[code message], response.parsed_body.keys.sort
      assert @row.reload.details["overtime_problem"]
      assert_equal 1, Log.where(action: "appointment.extra_problem").count
    end
    assert_operator version, :>, prior
    assert_empty ledger.rows
    @taker.update!(audit: {})
    request_overtime("proposal", selected(quote))
    refute @row.reload.details["overtime_problem"]
  end

  test "loss of eligibility after agreement persists a review and cannot create a supplement" do
    serving
    current = agreed_offer
    @taker.update!(audit: { blocked_service_ids: [ @service.id ] })
    request_overtime("purchase", selected(current), status: :conflict)
    assert_equal "overtime_review", response.parsed_body["code"]
    assert @row.reload.details["overtime_problem"]
    assert @row.details["overtime_offer"]
    assert_equal 1, Log.where(action: "appointment.extra_problem").count
    assert_empty ledger.rows
  end

  test "failed registrations roll back proposal, approval and supplement with the old version still reusable" do
    serving
    proof = quote
    fail_audit("extra_proposed") { request_overtime("proposal", selected(proof), status: :conflict) }
    assert_nil @row.reload.details["overtime_offer"]
    worker_offer(60)
    before = request_overtime("read")
    input = selected(before).merge(decision: "agree")
    fail_audit("extra_agreed") { request_overtime("response", input, status: :conflict) }
    assert_equal before, request_overtime("read")
    approved = request_overtime("response", input)
    fail_audit("extra_reserved") { request_overtime("purchase", selected(approved), status: :conflict) }
    assert_equal approved, request_overtime("read")
    assert_empty ledger.rows
    extra = request_overtime("purchase", selected(approved))
    assert_equal ledger.rows.sole.order_no, extra["segment_number"]
    request_overtime("read", number: extra["segment_number"], status: :not_found)
    request_overtime("purchase", selected(approved), number: extra["segment_number"], status: :not_found)
  end

  test "no additional coupon, card redemption or points when creating a pending segment" do
    card = pass_card
    @row = booked(card: card)
    begin_service
    before = card.reload.pass_entries.count
    input = selected(agreed_offer)
    request_overtime("purchase", input)
    assert_equal before, card.reload.pass_entries.count
    assert_equal 1, MarketingEvent.where(kind: "plan", action: "use").count
    assert_empty PointOperation.all
    assert_empty Fund.all
    assert_empty MarketingEvent.where(number: ledger.rows.sole.order_no)
  end

  test "malformed, stale, contaminated or forged approvals are not proof" do
    serving
    approved = agreed_offer
    valid = @row.reload.details
    [ { "key" => "short" }, { "from" => "administrator" }, { "buyer" => { "id" => @other.id, "version" => 0 } },
      { "worker" => { "id" => @other.id, "version" => 0 } }, { "plan" => valid["overtime_offer"]["plan"].merge("payable" => 1) } ].each do |change|
      @row.update!(details: valid.merge("overtime_offer" => valid["overtime_offer"].merge(change)))
      request_overtime("read", status: :conflict)
      request_overtime("purchase", selected(approved).merge(version: version), status: :conflict)
      assert_empty ledger.rows
    end
  end

  test "an unrelated historical agreement must not extend the displayed end time" do
    serving
    paid = settle(reserve)
    assert_equal stamp(@at + 310.minutes), request_overtime("read")["expected_end"]
    changed = paid.checkout.deep_dup
    changed["agreement"]["worker"]["id"] = @other.id
    # Simulate a damaged historical snapshot outside the validated writer.
    paid.update_column(:checkout, changed)
    request_overtime("read", status: :conflict)
    request_overtime("preview", { version: version, minutes: 60 }, status: :conflict)
    assert_nil @row.reload.details["overtime_offer"]
    assert_equal 1, ledger.rows.size
  end

  test "invalid supplement readback rolls the pending payment and its hold back together" do
    serving
    current = agreed_offer
    flow = Appointments::Overtime
    original = flow.instance_method(:purchase!)
    flow.define_method(:purchase!) do |*args, **options|
      original.bind_call(self, *args, **options) + 1
    end
    request_overtime("purchase", selected(current), status: :conflict)
    assert_equal current, request_overtime("read")
    assert_empty ledger.rows
    assert_empty Log.where(action: "appointment.extra_reserved")
  ensure
    flow.define_method(:purchase!, original) if original
  end

  test "all actions use exact inputs, valid tokens and privacy filtering" do
    previous = ENV["STARTER_DEMO_MODE"]
    serving
    proof = quote
    values = selected(proof)
    get root_path + "/overtime?minutes=1", headers: @auth
    assert_response :bad_request
    [ 0, 1.0, nil, -1, "20", 2**31 ].each do |value|
      request_overtime("preview", { version: version, minutes: value }, status: :bad_request)
    end
    [ "proposal", "response", "purchase" ].each do |action|
      input = action == "response" ? values.merge(decision: "agree") : values
      [ { staff: true }, { identity_id: @identity.id }, { version: nil }, { confirmation: "0" }, { transaction_no: "x" },
        { payable: 50.5 }, { decision: "worker" }, { confirmed: true } ].each do |change|
        request_overtime(action, input.merge(change), status: :bad_request)
      end
      request_overtime(action, input.except(:payable), status: :bad_request)
      post root_path + "/overtime/#{action}", headers: @auth, params: input
      assert_response :bad_request
      post root_path + "/overtime/#{action}?x=1", headers: @auth, params: input, as: :json
      assert_response :bad_request
    end
    post root_path + "/overtime/proposal", headers: @auth.merge("Content-Type" => "application/json"),
      params: values.to_json.sub("{", '{"minutes":1,')
    assert_response :bad_request
    ENV["STARTER_DEMO_MODE"] = "true"
    request_overtime("read")
    request_overtime("proposal", values, status: :unprocessable_content)
    ENV["STARTER_DEMO_MODE"] = previous
    logged = []
    watch = ->(event) { logged << event.payload[:params]["confirmation"] }
    ActiveSupport::Notifications.subscribed(watch, "start_processing.action_controller") do
      request_overtime("proposal", values)
    end
    assert_equal [ "[FILTERED]" ], logged
    assert_empty ledger.rows
  ensure
    ENV["STARTER_DEMO_MODE"] = previous
  end

  private

  def worker_offer(minutes)
    as_worker do
      plan = @person.preview(@row.id, version: version, minutes: minutes)
      @person.propose!(@row.id, version: version, minutes: minutes, ticket: plan["ticket"])
    end
  end

  def agreed_offer
    proposal = request_overtime("proposal", selected(quote))
    as_worker { @person.agree!(@row.id, version: proposal["version"]) }
    request_overtime("read")
  end

  def fail_audit(action)
    callback = ->(log) { raise Catalog::Error if log.action == "appointment.#{action}" }
    Log.set_callback(:create, :before, callback)
    yield
  ensure
    Log.skip_callback(:create, :before, callback)
  end

  def quote(minutes = 60) = request_overtime("preview", { version: version, minutes: minutes })
  def root_path(app = @apps.first, number = @row.order_no) = "/api/apps/wechat/#{app.appid}/appointments/#{number}"
  def stamp(time) = time.utc.iso8601(3)

  def selected(data)
    { version: data.fetch("version"), minutes: data.dig("plan", "minutes"),
      payable: data.dig("plan", "payable"), confirmation: data.fetch("confirmation") }
  end

  def headers_for(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def request_overtime(action, input = {}, app: @apps.first, headers: @auth, number: @row.order_no, status: :ok)
    path = root_path(app, number) + "/overtime"
    if action == "read"
      get path, headers: headers
    else
      post path + "/#{action}", params: input, headers: headers, as: :json
    end
    assert_response status
    return unless status == :ok

    data = response.parsed_body
    assert_equal number, data["number"]
    assert_equal version, data["version"]
    assert_includes response.headers["Cache-Control"], "no-store"
    keys = case action
    when "preview" then %w[confirmation plan]
    when "purchase" then %w[amount_due expires_at minutes segment_number segment_version]
    else %w[approved confirmation expected_end from plan]
    end
    assert_equal (keys + %w[number version]).sort, data.keys.sort
    if data["plan"]
      assert_equal %w[end_at minutes payable start_at unit_cents unit_minutes units], data["plan"].keys.sort
      assert_equal data.dig("plan", "unit_minutes") * data.dig("plan", "units"), data.dig("plan", "minutes")
      assert_equal data.dig("plan", "unit_cents") * data.dig("plan", "units"), data.dig("plan", "payable")
      assert_match(/\A[0-9a-f]{64}\z/, data["confirmation"])
    end
    data
  end
end
