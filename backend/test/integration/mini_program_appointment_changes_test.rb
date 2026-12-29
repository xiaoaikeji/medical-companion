require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class MiniProgramAppointmentChangesTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival

  Change = Appointments::Change

  setup do
    prepare_appointments
    arrival_setup
    @later = @at + 1.day
    @headers = auth
  end

  test "only the buyer can request a later slot, view once across apps, then accept the same worker" do
    @row = booked
    payment = @row.attributes.slice("paid", "payment_status", "checkout")
    previous = @row.assignment.fetch("attempt_no")
    body = reschedule
    assert_equal "requested", submit_action("request", body)["state"]
    reject("request", body)
    assert_equal @at, @row.reload.scheduled_at
    propose
    offer = receipt
    assert_equal [ @taker.id, @taker.nickname, stamp(@later), stamp(@at), @taker.id, 0, [] ],
      offer.values_at("taker_id", "nickname", "start_at", "previous_start", "previous_person", "difference", "duplicates")
    assert Time.iso8601(offer["reply_due_at"]) <= @later
    travel 1.minute
    assert_equal offer, submit_action("receipt", { version: version }, app: @apps.last)
    assert_equal 1, Log.where(action: "appointment.change_received", target_id: @row.id).count
    body = agree(offer)
    assert_equal "applied", submit_action("response", body, app: @apps.last)["state"]
    reject("response", body)
    assert_equal @later, @row.reload.scheduled_at
    assert_equal previous, @row.assignment["attempt_no"]
    assert_equal payment, @row.attributes.slice("paid", "payment_status", "checkout")
  end

  test "replacement uses another worker and a new round only after buyer agreement" do
    @row = booked
    old = @row.assignment["attempt_no"]
    replacement = Taker.create!(area: @area, user: @other, name: "韩宁", nickname: "小韩", status: 1,
      phone: "13000000999", profile: @taker.profile)
    reason = "希望换一位熟悉院区的人员"
    logged = []
    capture = ->(event) { logged << event.payload[:params] }
    ActiveSupport::Notifications.subscribed(capture, "start_processing.action_controller") do
      assert_equal "requested", submit_action("request", { version: version, kind: "replace", reason: reason })["state"]
    end
    assert_equal "[FILTERED]", logged.sole["reason"]
    assert_equal "[FILTERED]", request.filtered_parameters["reason"]
    assert_equal reason, @row.reload.details.dig("change", "reason")
    assert_equal @taker.id, @row.reload.taker_id
    propose(@at)
    offer = receipt
    assert_equal replacement.id, offer["taker_id"]
    assert_equal "applied", submit_action("response", agree(offer))["state"]
    assert_equal replacement.id, @row.reload.taker_id
    refute_equal old, @row.assignment["attempt_no"]
    assert_equal "invited", @row.assignment["status"]
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    assert_equal "业务调整", filter.filter("reason" => "业务调整")["reason"]
  end

  test "declining an alternative keeps an available arrangement" do
    @row = booked
    propose
    receipt
    assert_equal "kept", submit_action("response", { version: version, decision: "decline" })["state"]
    assert_equal [ @at, @taker.id, "accepted" ], [ @row.reload.scheduled_at, @row.taker_id, @row.assignment["status"] ]
  end

  test "declining all after an invitation was withdrawn requires another review" do
    @row = booked(accept: false)
    Appointments::Dispatch.withdraw!(@desk, @row.id, version: version, attempt: @row.assignment["attempt_no"], reason: "verify")
    propose
    receipt
    assert_equal "review", submit_action("response", { version: version, decision: "decline_all" })["state"]
    assert_equal "pending_confirmation", @row.reload.status
    assert_equal 0, @row.refunded
  end

  test "a confirmed loss and refusal of all alternatives records refund review without claiming cash returned" do
    @row = booked
    as_worker { Change.exit!(@session, @row.id, **current(@row), reason: "临时有事") }
    Change.resolve!(@desk, @row.id, version: version, operation: "approve", note: "双方已核实")
    propose
    receipt
    assert_equal "refund", submit_action("response", { version: version, decision: "decline_all" })["state"]
    assert_equal [ "cancelled", "covered", 0 ], @row.reload.values_at(:status, :payment_status, :refunded)
  end

  test "the overlapping appointment must match its current number, owner and version exactly" do
    @service.update!(rules: @service.rules.merge("requires_presence" => false, "required_documents" => [ 1 ]))
    @values[:service_version] = @service.lock_version
    @row = booked
    sibling = record(@a, "related", at: @later)
    propose
    offer = receipt
    entry = { "order_id" => sibling.id, "number" => sibling.order_no, "version" => sibling.lock_version }
    assert_equal [ entry ], offer["duplicates"]
    [ [], [ entry.merge("number" => @row.order_no) ], [ entry.merge("order_id" => @row.id) ],
      [ entry.merge("version" => sibling.lock_version + 1) ] ].each do |items|
      reject("response", agree(offer).merge(confirmed_duplicates: items))
    end
    assert_equal "applied", submit_action("response", agree(offer))["state"]
  end

  test "withdrawn, busy and expired offers cannot change the original slot" do
    @row = booked
    propose
    offer = receipt
    @taker.update!(status: 4)
    reject("response", agree(offer))
    @taker.update!(status: 1)
    travel_to Time.iso8601(offer["reply_due_at"]) + 1.second
    reject("receipt", { version: version })
    reject("response", agree(offer))
    assert_equal @at, @row.reload.scheduled_at
  end

  test "wrong app, worker, another buyer, invalid numbers and missing tokens cannot operate on a booking" do
    @row = booked
    original = @row.attributes
    [ "request", "receipt", "response" ].each do |action|
      post path(action), params: reschedule, as: :json
      assert_response :unauthorized
      post path(action, app: @apps.last), headers: @headers, params: reschedule, as: :json
      assert_response :unauthorized
      [ [ @other, @apps.first ], [ @worker, @apps.last ] ].each do |user, app|
        post path(action, app: app), headers: auth(user, app), params: reschedule, as: :json
        assert_response :not_found
        assert_empty response.body
      end
    end
    post path("request", number: "#{@row.order_no}.json"), headers: @headers, params: reschedule, as: :json
    assert_response :not_found
    assert_equal original, @row.reload.attributes
  end

  test "only an exact JSON body is accepted, including canonical UTC minute and an explicit duplicate list on agreement" do
    @row = booked
    input = reschedule
    wrong = [ input.except(:version), input.merge(reason: "请改期"), input.merge(kind: "cancel"),
      input.merge(kind: "replace"), input.merge(version: false), input.merge(version: -1), input.merge(version: 2**53),
      input.merge(version: "1"), input.merge(version: 1.0), input.merge(user_id: @other.id), input.merge(start_at: @later.iso8601),
      input.merge(start_at: stamp(@later + 1.second)), input.merge(start_at: "2027-02-30T04:00:00.000Z"),
      { version: version, kind: "replace", reason: " " }, { version: version, kind: "replace", reason: [ "请换人" ] } ]
    wrong.each { |body| reject("request", body, :bad_request) }
    post path("request"), headers: @headers, params: input
    assert_response :bad_request
    post "#{path('request')}?version=0", headers: @headers, params: input, as: :json
    assert_response :bad_request
    post path("request"), headers: @headers.merge("CONTENT_TYPE" => "application/json"),
      params: %({"version":0,"version":#{version},"kind":"replace","reason":"更换"})
    assert_response :bad_request
    reject("receipt", input, :bad_request)
    propose
    offer = receipt
    body = agree(offer)
    duplicate = { order_id: @row.id, number: @row.order_no, version: version }
    [ nil, {}, [ nil ], [ duplicate.merge(extra: true) ], [ duplicate.merge(order_id: 0) ],
      [ duplicate.merge(version: 2**53) ], [ duplicate.merge(number: 1) ] ].each do |items|
      reject("response", body.merge(confirmed_duplicates: items), :bad_request)
    end
    reject("response", body.except(:confirmed_duplicates), :bad_request)
    reject("response", body.merge(decision: "decline"), :bad_request)
    reject("response", body.merge(decision: "reselect"), :bad_request)
  end

  test "demo mode blocks all three writes without issuing a receipt" do
    @row = booked
    original = @row.attributes
    old = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "1"
    %w[request receipt response].each do |action|
      post path(action), headers: @headers, params: { version: version }, as: :json
      assert_response :unprocessable_content
      assert_equal "demo_submission_blocked", response.parsed_body["code"]
    end
    assert_equal original, @row.reload.attributes
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "invalid response after receipt rolls back the timer and audit" do
    @row = booked
    propose
    service = Change.method(:receive!)
    [ { nickname: "" }, { previous_start: nil } ].each do |invalid|
      Change.define_singleton_method(:receive!) { |*args, **kw| service.call(*args, **kw).merge(invalid) }
      assert_no_difference("Log.count") { reject("receipt", { version: version }) }
    end
    assert_equal "proposed", @row.reload.details.dig("change", "state")
    assert_nil @row.details.dig("change", "due")
  ensure
    Change.define_singleton_method(:receive!, service) if service
  end

  test "invalid result version after agreement rolls back the business update and audit" do
    @row = booked
    propose
    offer = receipt
    service = Change.method(:respond!)
    Change.define_singleton_method(:respond!) { |*args, **kw| service.call(*args, **kw) + 1 }
    assert_no_difference("Log.count") { reject("response", agree(offer)) }
    assert_equal @at, @row.reload.scheduled_at
  ensure
    Change.define_singleton_method(:respond!, service) if service
  end

  private

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(action, app: @apps.first, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/change/#{action}"
  end

  def stamp(value) = value.utc.iso8601(3)
  def version = @row.reload.lock_version
  def reschedule = { version: version, kind: "reschedule", start_at: stamp(@later) }
  def agree(offer) = { version: offer.fetch("version"), decision: "agree", confirmed_duplicates: offer.fetch("duplicates") }
  def receipt = submit_action("receipt", { version: version })

  def propose(at = @later)
    choice = Change.options(@desk, @row.id, version: version, at: at).sole
    Change.propose!(@desk, @row.id, version: version, ticket: choice.ticket)
    @row.reload
  end

  def submit_action(action, body, app: @apps.first)
    post path(action, app: app), headers: auth(@buyer, app), params: body, as: :json
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    result = response.parsed_body
    keys = action == "receipt" ? %w[difference duplicates nickname number previous_person previous_start reply_due_at start_at taker_id version] : %w[number state version]
    assert_equal keys, result.keys.sort
    assert_equal [ @row.order_no, version ], result.values_at("number", "version")
    result
  end

  def reject(action, body, status = :conflict)
    original = @row.reload.attributes
    post path(action), headers: @headers, params: body, as: :json
    assert_response status
    assert_equal status == :conflict ? "change_unavailable" : "invalid_change", response.parsed_body["code"]
    assert_equal original, @row.reload.attributes
  end
end
