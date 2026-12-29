require "test_helper"
require_relative "../support/appointment_setup"

class MiniProgramAppointmentCoordinationsTest < ActionDispatch::IntegrationTest
  include AppointmentSetup

  Flow = Appointments::Coordination

  setup do
    prepare_appointments
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 45))
    @desk = create_authorized_admin!(username: "coordination_desk", role: "customer_service")
    @headers = auth
    @row = record(@a, "unpaid", at: @at + 4.hours, accept_coordination: true)
  end

  test "a verified receipt starts one deadline, preserves snapshot price and never holds staff or opens payment" do
    original = @row.snapshot
    @service.update!(price: 21999)
    propose
    assert_nil Flow.deadline(@row)
    reject("response", { version: version, decision: "agree", confirmed_duplicates: [] })
    stale = version
    offer = receipt
    assert_equal [ @taker.id, @taker.nickname, @at.utc.iso8601(3), 18800, nil, 0, [] ],
      offer.values_at("taker_id", "nickname", "start_at", "price", "amount_due", "difference", "duplicates")
    assert_in_delta 45.minutes, Time.iso8601(offer["reply_due_at"]) - Time.current, 2
    reject("receipt", { version: stale })
    travel 5.minutes
    assert_equal offer, submit_action("receipt", { version: version }, app: @apps.last)
    assert_equal 1, Log.where(target_id: @row.id, action: "appointment.notified").count
    assert_equal "agreed", submit_action("response", agree(offer), app: @apps.last)["state"]
    reject("response", agree(offer))
    assert_equal original, @row.reload.snapshot
    assert_equal [ @at + 4.hours, nil, nil ], [ @row.scheduled_at, @row.amount_due, @row.expires_at ]
    assert Flow.open?(@row)
    assert_nil @row.checkout
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
  end

  test "a decline closes only the unpaid request and cannot be replayed" do
    propose
    receipt
    body = { version: version, decision: "decline" }
    assert_equal "declined", submit_action("response", body)["state"]
    reject("response", body)
    assert_equal [ "cancelled", "closed", 0, 0 ], @row.reload.values_at(:status, :payment_status, :paid, :refunded)
    assert_empty @row.refund_items
  end

  test "an invalidated worker blocks agreement but a new choice can be requested" do
    propose
    old = receipt
    propose(@at + 1.hour)
    reject("response", agree(old))
    current = receipt
    @taker.update!(profile: @taker.profile.merge("schedule" => {}))
    reject("response", agree(current))
    assert_equal "reselect", submit_action("response", { version: version, decision: "reselect" })["state"]
    assert Flow.open?(@row.reload)
    assert_nil Flow.deadline(@row)
  end

  test "the scheduled start caps the deadline and an overdue action does not close the order itself" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 5000))
    propose
    offer = receipt
    assert_equal @at.utc.iso8601(3), offer["reply_due_at"]
    travel_to @at
    reject("response", agree(offer))
    reject("receipt", { version: version })
    assert_equal "notified", @row.reload.coordination["state"]
    assert Flow.open?(@row)
  end

  test "a changed deadline setting or an unavailable plan cannot start the clock" do
    reject("receipt", { version: version })
    propose
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 25))
    reject("receipt", { version: version })
    assert_nil Flow.deadline(@row.reload)
  end

  test "only the fresh overlapping booking tuple is usable and it cannot be replaced by a different number" do
    @service.update!(rules: @service.rules.merge("requires_presence" => false))
    @values[:service_version] = @service.lock_version
    @row = record(@a, "delegate", at: @at + 7.hours, accept_coordination: true)
    sibling = record(@a, "overlap")
    propose
    offer = receipt
    tuple = { "order_id" => sibling.id, "number" => sibling.order_no, "version" => sibling.lock_version }
    assert_equal [ tuple ], offer["duplicates"]
    [ [], [ tuple.merge("number" => @row.order_no) ], [ tuple.merge("order_id" => @row.id) ],
      [ tuple.merge("version" => sibling.lock_version + 1) ] ].each do |items|
      reject("response", agree(offer).merge(confirmed_duplicates: items))
    end
    assert_equal "agreed", submit_action("response", agree(offer))["state"]
    assert_equal [ tuple ], @row.reload.coordination["confirmed_duplicates"]
    assert_nil @row.amount_due
  end

  test "a response with unrelated appointment data rolls back both the new deadline and audit" do
    unrelated = record(@c, "another", patient_id: @foreign.id, patient_version: @foreign.lock_version)
    propose
    entries = [ { order_id: unrelated.id, number: unrelated.order_no, version: unrelated.lock_version } ]
    service = Flow.method(:receive!)
    Flow.define_singleton_method(:receive!) { |*args, **kw| service.call(*args, **kw).with(duplicates: entries) }
    assert_no_difference("Log.count") { reject("receipt", { version: version }) }
    assert_nil Flow.deadline(@row.reload)
    assert_equal "proposed", @row.coordination["state"]
    refute_includes response.body, unrelated.order_no
  ensure
    Flow.define_singleton_method(:receive!, service) if service
  end

  test "a fabricated total cannot commit a receipt" do
    propose
    service = Flow.method(:receive!)
    Flow.define_singleton_method(:receive!) { |*args, **kw| service.call(*args, **kw).with(amount_due: 0) }
    assert_no_difference("Log.count") { reject("receipt", { version: version }) }
    assert_nil Flow.deadline(@row.reload)
  ensure
    Flow.define_singleton_method(:receive!, service) if service
  end

  test "a wrong response state after agreement rolls the entire operation back" do
    propose
    offer = receipt
    service = Flow.method(:respond!)
    Flow.define_singleton_method(:respond!) do |*args, **kw|
      result = service.call(*args, **kw)
      result.details["assignment"]["coordination"]["state"] = "checkout"
      result
    end
    assert_no_difference("Log.count") { reject("response", agree(offer)) }
    assert_equal "notified", @row.reload.coordination["state"]
  ensure
    Flow.define_singleton_method(:respond!, service) if service
  end

  test "a different buyer, wrong app, worker, deleted patient or invalid number cannot act" do
    appointment_session(@apps.last, @worker)
    propose
    original = @row.attributes
    [ "receipt", "response" ].each do |action|
      body = { version: version }
      body.merge!(decision: "decline") if action == "response"
      post path(action), params: body, as: :json
      assert_response :unauthorized
      post path(action, app: @apps.last), headers: @headers, params: body, as: :json
      assert_response :unauthorized
      [ [ @worker, @apps.last ], [ @other, @apps.first ] ].each do |user, app|
        post path(action, app: app), headers: auth(user, app), params: body, as: :json
        assert_response :not_found
        assert_empty response.body
      end
      post path(action, number: "not-a-number"), headers: @headers, params: body, as: :json
      assert_response :not_found
    end
    @patient.update_column(:deleted_at, Time.current)
    post path("receipt"), headers: @headers, params: { version: version }, as: :json
    assert_response :not_found
    assert_equal original, @row.reload.attributes
  end

  test "strict JSON excludes staff, price, cancel, payment, hidden duplicates and every extra field" do
    propose
    [ {}, { version: -1 }, { version: 1.0 }, { version: "1" }, { version: 2**53 }, { version: version, price: 1 },
      { version: version, taker_id: @taker.id } ].each do |body|
      reject("receipt", body, :bad_request)
    end
    post path("receipt"), headers: @headers, params: { version: version }
    assert_response :bad_request
    post "#{path('receipt')}?user_id=#{@buyer.id}", headers: @headers, params: { version: version }, as: :json
    assert_response :bad_request
    offer = receipt
    input = agree(offer)
    [ "cancel", "checkout", "pay", "decline_all", "agree", false ].each do |decision|
      reject("response", { version: version, decision: decision }, :bad_request)
    end
    reject("response", input.merge(decision: "decline"), :bad_request)
    reject("response", input.merge(amount_due: 0), :bad_request)
    [ nil, {}, [ nil ], [ { order_id: 1, number: @row.order_no, version: version, extra: "x" } ] ].each do |items|
      reject("response", input.merge(confirmed_duplicates: items), :bad_request)
    end
  end

  test "the demo guard rejects both writes before the original action" do
    propose
    old = ENV["STARTER_DEMO_MODE"]
    original = @row.attributes
    ENV["STARTER_DEMO_MODE"] = "1"
    [ "receipt", "response" ].each do |action|
      post path(action), headers: @headers, params: { version: version }, as: :json
      assert_response :unprocessable_content
      assert_equal "demo_submission_blocked", response.parsed_body["code"]
    end
    assert_equal original, @row.reload.attributes
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "an invalid offer price rolls back the receipt and response deadline" do
    propose
    service = Flow.method(:receive!)
    Flow.define_singleton_method(:receive!) { |*args, **kw| service.call(*args, **kw).with(price: 0) }
    assert_no_difference("Log.count") { reject("receipt", { version: version }) }
    assert_nil Flow.deadline(@row.reload)
  ensure
    Flow.define_singleton_method(:receive!, service) if service
  end

  private

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(action, app: @apps.first, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/coordination/#{action}"
  end

  def propose(at = @at)
    ticket = Flow.options(@desk, @row.id, version: version, at: at).sole.ticket
    @row = Flow.propose!(@desk, @row.id, version: version, ticket: ticket)
  end

  def version = @row.reload.lock_version
  def receipt = submit_action("receipt", { version: version })
  def agree(offer) = { version: offer.fetch("version"), decision: "agree", confirmed_duplicates: offer.fetch("duplicates") }

  def submit_action(action, body, app: @apps.first)
    post path(action, app: app), headers: auth(@buyer, app), params: body, as: :json
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    result = response.parsed_body
    keys = action == "receipt" ? %w[amount_due difference duplicates nickname number price reply_due_at start_at taker_id version] : %w[number state version]
    assert_equal keys, result.keys.sort
    assert_equal [ @row.order_no, version ], result.values_at("number", "version")
    result
  end

  def reject(action, body, status = :conflict)
    original = @row.reload.attributes
    post path(action), headers: @headers, params: body, as: :json
    assert_response status
    assert_equal status == :conflict ? "coordination_unavailable" : "invalid_coordination", response.parsed_body["code"]
    assert_equal original, @row.reload.attributes
  end
end
