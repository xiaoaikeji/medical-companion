require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentBenefitActionsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService

  BENEFIT = "benefit_requests"
  PASS = "pass_returns"
  NOTE = "请核对原服务未完成的陪同环节"

  test "mixed benefits issue a stable scoped preview, submit one request and post nothing to any ledger" do
    complete_points
    start = version
    offer = preview_action(BENEFIT)
    assert_equal 5000, offer["points"]
    assert_equal({ "name" => "陪诊关怀券", "expired" => false, "handled" => false }, offer["coupon"])
    assert_equal offer, preview_action(BENEFIT)
    alternate = preview_action(BENEFIT, app: @apps.last)
    refute_equal alternate["confirmation"], offer["confirmation"]
    reject_action(BENEFIT, input(offer), app: @apps.last)
    reject_action(PASS, input(offer))
    reject_action("#{PASS}/preview", { version: start })
    logs = []
    capture = ->(event) { logs << event.payload[:params] }
    result = ActiveSupport::Notifications.subscribed(capture, "start_processing.action_controller") do
      submit_action(BENEFIT, input(alternate), app: @apps.last)
    end
    [ logs.sole, request.filtered_parameters ].each do |params|
      assert_equal [ "[FILTERED]", "[FILTERED]" ], params.values_at("reason", "confirmation")
    end
    item = @row.benefit_reviews.sole
    assert_equal [ @buyer.id, start, @row.order_no, "requested" ],
      item.values_at("applicant_id", "version", "order_no", "status")
    assert_equal UserApp.for_app(@apps.last).find_by!(user: @buyer).id, item["identity_id"]
    assert_equal NOTE, Appointments::BenefitRequest.note(@row, item)
    refute_includes @row.details.to_json, NOTE
    refute_includes Log.pluck(:details).to_json, NOTE
    refute_includes response.body, item["number"]
    reject_action(BENEFIT, input(alternate), app: @apps.last)
    reject_action("#{BENEFIT}/preview", { version: version })
    assert_history(BENEFIT, result)
    assert_equal 0, @buyer.reload.points
    assert_equal "used", Coupon.find(@row.checkout["coupon_id"]).state
    assert_empty @row.pass_returns
  end

  test "coupon only, no synthetic points and a new confirmation on expiry" do
    finish_order(booked)
    offer = preview_action(BENEFIT)
    assert_nil offer["points"]
    refute offer.dig("coupon", "expired")
    travel 3.days
    reject_action(BENEFIT, input(offer))
    current = preview_action(BENEFIT)
    assert current.dig("coupon", "expired")
    refute_equal offer["confirmation"], current["confirmation"]
    submit_action(BENEFIT, input(current))
    assert_equal 1, Coupon.where(user: @buyer).count
    assert_equal "used", Coupon.find(@row.checkout["coupon_id"]).state
  end

  test "points only, balance changes invalidate the original ticket even without a new order version" do
    complete_points(coupon: false)
    original = preview_action(BENEFIT)
    assert_nil original["coupon"]
    assert_equal 29800, original["points"]
    grant_points(3)
    assert_equal original["version"], version
    reject_action(BENEFIT, input(original))
    offer = preview_action(BENEFIT)
    refute_equal offer["confirmation"], original["confirmation"]
    submit_action(BENEFIT, input(offer))
    assert_equal 3, @buyer.reload.points
    assert_empty PointOperation.where(user: @buyer, kind: "return")
  end

  test "a pass request records the original redeemed group without restoring a unit, editing progress or refunding" do
    card = pass_card
    finish_order(booked(card: card))
    offer = preview_action(PASS, app: @apps.last)
    assert_equal [ "门诊关怀卡", "门诊陪同", 0, 1, false ], offer.values_at("name", "group", "remaining", "units", "expired")
    reject_action(BENEFIT, input(offer))
    reject_action("#{BENEFIT}/preview", { version: version })
    reject_action(PASS, input(offer))
    before = card.reload.attributes
    entry = card.pass_entries.sole
    receipt = submit_action(PASS, input(offer), app: @apps.last)
    item = @row.pass_returns.sole
    assert_equal NOTE, Appointments::PassReturn.note(@row, item)
    assert_equal entry.id, item["entry_id"]
    assert_equal before, card.reload.attributes
    assert_equal "confirmed", entry.reload.state
    assert_equal({ "office" => 0 }, card.remaining)
    assert_empty @row.benefit_reviews
    reject_action(PASS, input(offer), app: @apps.last)
    assert_history(PASS, receipt)
  end

  test "pass expiry invalidates an old confirmation and the user is never promised a usable unit" do
    card = pass_card
    finish_order(booked(card: card))
    offer = preview_action(PASS)
    travel_to card.reload.expires_at + 1.minute
    reject_action(PASS, input(offer))
    current = preview_action(PASS)
    assert current["expired"]
    refute_equal current["confirmation"], offer["confirmation"]
    submit_action(PASS, input(current))
    assert_equal "confirmed", card.pass_entries.sole.state
  end

  test "different orders, apps, people, invalid sessions and revoked origin bindings cannot carry the confirmation" do
    finish_order(booked)
    offer = preview_action(BENEFIT)
    @at += 6.hours
    @row = booked(key: "other", at: @at)
    finish_order(@row)
    current = preview_action(BENEFIT, app: @apps.last)
    reject_action(BENEFIT, input(offer).merge(version: version))
    headers = headers_for(@buyer)
    bodies = { "#{BENEFIT}/preview" => { version: version }, BENEFIT => input(current),
      "#{PASS}/preview" => { version: version }, PASS => input(current) }
    bodies.each do |action, body|
      post path(action), params: body, as: :json
      assert_response :unauthorized
      post path(action, app: @apps.last), params: body, headers: headers, as: :json
      assert_response :unauthorized
      [ [ @other, @apps.first ], [ @worker, @apps.last ] ].each do |user, app|
        post path(action, app: app), headers: headers_for(user, app), params: body, as: :json
        assert_response :not_found
        assert_empty response.body
      end
      post path(action, number: "01"), params: body, headers: headers, as: :json
      assert_response :not_found
    end
    UserApp.for_app(@apps.first).find_by!(user: @buyer).update!(status: "disabled")
    reject_action(BENEFIT, input(current), app: @apps.last)
    assert_empty @row.reload.benefit_reviews
  end

  test "stale versions, altered confirmations and replay with fresh order versions are refused" do
    finish_order(booked)
    offer = preview_action(BENEFIT)
    body = input(offer)
    reject_action(BENEFIT, body.merge(confirmation: "f" * 64))
    @row.update!(details: @row.details.merge("changed" => true))
    reject_action("#{BENEFIT}/preview", { version: offer["version"] })
    reject_action(BENEFIT, body)
    reject_action(BENEFIT, body.merge(version: version))
    assert_empty @row.benefit_reviews
  end

  test "a cash service, a supplement, and unfinished bookings cannot reach either non-cash request" do
    serving(cash: true)
    supplement = reserve
    [ BENEFIT, PASS ].each do |kind|
      reject_action("#{kind}/preview", { version: version })
      post path("#{kind}/preview", number: supplement.order_no), params: { version: supplement.lock_version }, headers: headers_for(@buyer), as: :json
      assert_response :not_found
      assert_empty response.body
    end
    assert_empty @row.benefit_reviews
    assert_empty @row.pass_returns
  end

  test "only exact JSON version, confirmation and a protected reason cross the boundary" do
    finish_order(booked)
    valid = input(preview_action(BENEFIT))
    [ BENEFIT, PASS ].each do |kind|
      route = "#{kind}/preview"
      [ {}, { version: -1 }, { version: 1.0 }, { version: 2**53 }, { version: "1" }, valid,
        { version: version, ticket: "ticket" }, { version: version, user_id: @buyer.id } ].each do |body|
        reject_action(route, body, :bad_request)
      end
      [ { confirmation: "F" * 64 }, { confirmation: "a" * 63 }, { confirmation: [] }, { reason: " " }, { reason: nil },
        { reason: [] }, { ticket: "a" }, { party: "platform" }, { order_id: @row.id }, { status: "approved" } ].each do |extra|
        reject_action(kind, valid.merge(extra), :bad_request)
      end
      reject_action(kind, valid.except(:reason), :bad_request)
      reject_action(kind, valid.merge(reason: "请拨打 123-4567"))
      reject_action(kind, valid.merge(reason: "请" * 301))
      post path(kind), headers: headers_for(@buyer), params: valid
      assert_response :bad_request
      post "#{path(kind)}?user_id=1", headers: headers_for(@buyer), params: valid, as: :json
      assert_response :bad_request
    end
  end

  test "demo mode blocks all four operations" do
    finish_order(booked)
    valid = input(preview_action(BENEFIT))
    old = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "1"
    [ BENEFIT, PASS ].each do |kind|
      [ [ kind, valid ], [ "#{kind}/preview", { version: version } ] ].each do |action, body|
        post path(action), headers: headers_for(@buyer), params: body, as: :json
        assert_response :unprocessable_content
        assert_equal "demo_submission_blocked", response.parsed_body["code"]
      end
    end
    assert_empty @row.reload.benefit_reviews
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "malformed projection and missing entitlement cannot expose a confirmation" do
    finish_order(booked)
    flow = Appointments::BenefitRequest
    original = flow.method(:preview)
    [ { "points" => -1 }, { "coupon" => { "name" => "券", "handled" => false, "expired" => nil } },
      { "coupon" => nil, "points" => 0 }, { "ticket" => nil } ].each do |fields|
      flow.define_singleton_method(:preview) { |*args| original.call(*args).merge(fields) }
      reject_action("#{BENEFIT}/preview", { version: version })
    end
  ensure
    flow.define_singleton_method(:preview, original) if original
  end

  test "the pass group cannot show a nonexistent unit or a nonboolean expiration" do
    finish_order(booked(card: pass_card))
    flow = Appointments::PassReturn
    original = flow.method(:preview)
    [ { "remaining" => 1 }, { "units" => 2**53 }, { "expired" => 0 }, { "name" => "" } ].each do |fields|
      flow.define_singleton_method(:preview) { |*args| original.call(*args).merge(fields) }
      reject_action("#{PASS}/preview", { version: version })
    end
  ensure
    flow.define_singleton_method(:preview, original) if original
  end

  test "an audit failure and an inconsistent receipt roll back the whole application" do
    finish_order(booked)
    body = input(preview_action(BENEFIT))
    callback = ->(event) { raise Catalog::Error if event.action == "appointment.benefit_requested" }
    Log.set_callback(:create, :before, callback)
    reject_action(BENEFIT, body)
    Log.skip_callback(:create, :before, callback)
    callback = nil
    flow = Appointments::BenefitRequest
    original = flow.method(:request!)
    flow.define_singleton_method(:request!) { |*args, **kw| original.call(*args, **kw).merge("number" => "BR1Xwrong") }
    reject_action(BENEFIT, body)
    assert_empty @row.benefit_reviews
  ensure
    Log.skip_callback(:create, :before, callback) if callback
    flow.define_singleton_method(:request!, original) if original
  end

  private

  def complete_points(coupon: true)
    @service.update!(rules: @service.rules.merge("points" => { "redeem" => true, "cap" => 100, "per_yuan" => 100, "reward" => 1 }))
    args = { key: "benefit", values: @values.merge(at: @at, service_version: @service.lock_version, requested_taker_id: @taker.id) }
    grant_points(coupon ? 5000 : 29800)
    choice = coupon ? { choice: "coupon", coupon_id: voucher(24800).id } : { choice: "none" }
    ticket = @intake.preview(**args, **choice, use_points: true).ticket
    row = @intake.record!(**args, ticket: ticket)
    @pay.cover!(row.id, ticket: ticket)
    Appointments::Dispatch.direct!(row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: row.id, **current(row.reload), answer: :accept) }
    finish_order(row)
  end

  def finish_order(order)
    @row = order
    begin_service
    travel 4.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Appointments::Completion.confirm!(@b, @row.id, version: version)
    @row.reload
  end

  def headers_for(user, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(action, app: @apps.first, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/#{action}"
  end

  def input(offer)
    { version: offer["version"], confirmation: offer["confirmation"], reason: "  #{NOTE}  " }
  end

  def preview_action(kind, app: @apps.first)
    headers = headers_for(@buyer, app)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      invoke_action("#{kind}/preview", { version: version }, headers, app)
    end
  end

  def submit_action(kind, body, app: @apps.first)
    result = nil
    assert_no_difference([ "PointOperation.count", "Fund.count", "PassEntry.count", "MarketingEvent.count" ]) do
      result = invoke_action(kind, body, headers_for(@buyer, app), app)
    end
    result
  end

  def invoke_action(action, body, headers, app)
    post path(action, app: app), params: body, headers: headers, as: :json
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    data = response.parsed_body
    assert_equal [ @row.order_no, version ], data.values_at("number", "version")
    if action.end_with?("/preview")
      assert_equal body[:version], data["version"]
      assert_match(/\A[0-9a-f]{64}\z/, data["confirmation"])
      keys = action.start_with?(BENEFIT) ? %w[confirmation coupon number points version] : %w[confirmation expired group name number remaining units version]
    else
      assert_operator data["version"], :>, body[:version]
      assert_equal "requested", data["status"]
      assert_equal Time.iso8601(data["requested_at"]).utc.iso8601(3), data["requested_at"]
      keys = %w[number requested_at status version]
    end
    assert_equal keys, data.keys.sort
    data
  end

  def assert_history(kind, result)
    get path(kind), headers: headers_for(@buyer)
    assert_response :ok
    entry = response.parsed_body.fetch("items").sole
    assert_equal [ "requested", result["requested_at"] ], entry.values_at("status", "requested_at")
    assert_empty @row.reload.refund_items
  end

  def reject_action(action, body, status = :conflict, app: @apps.first)
    before = @row.reload.attributes
    assert_no_difference("Log.count") do
      post path(action, app: app), headers: headers_for(@buyer, app), params: body, as: :json
      assert_response status
      assert_equal status == :conflict ? "benefit_unavailable" : "invalid_benefit_request", response.parsed_body["code"]
    end
    assert_equal before, @row.reload.attributes
  end
end
