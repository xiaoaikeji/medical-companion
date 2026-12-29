require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentRefundActionsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService

  Completion = Appointments::Completion
  NOTE = "请核对约定的取报告环节"
  MAX = 9_007_199_254_740_991

  setup { Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 }) }

  test "a preview never pauses completion, a new reservation pauses once and replay cannot spend the remainder" do
    finish_booking(confirm: false)
    due = @row.fulfillment.fetch("completion_due_at")
    offer = estimate(@row, 1000)
    assert_equal offer, estimate(@row, 1000)
    assert_equal due, @row.reload.fulfillment["completion_due_at"]
    assert_empty @row.refund_items
    alternate = estimate(@row, 1000, app: @apps.last)
    refute_equal offer["confirmation"], alternate["confirmation"]
    reject_refund(@row, application(offer), app: @apps.last)
    reject_refund(@row, application(offer).merge(requested_cents: 1001))

    logs = []
    capture = ->(event) { logs << event.payload[:params] }
    ActiveSupport::Notifications.subscribed(capture, "start_processing.action_controller") do
      accept_refund(@row, alternate, app: @apps.last)
    end
    [ logs.first, request.filtered_parameters ].each do |params|
      assert_equal [ "[FILTERED]", "[FILTERED]" ], params.values_at("reason", "confirmation")
    end
    assert_history(@row)
    assert_nil @row.fulfillment["completion_due_at"]
    assert_equal 24.hours.to_i, @row.fulfillment["completion_remaining_seconds"]
    reject_refund(@row, application(alternate), app: @apps.last)
    reject_refund(@row, application(alternate).merge(version: version), app: @apps.last)
    travel 1.hour
    remaining = estimate(@row, nil)
    assert_equal [ nil, 1000, 28800, nil, "manual" ], remaining.values_at("requested_cents", "reserved_cents", "amount_cents", "suggested_cents", "basis")
    accept_refund(@row, remaining)
    assert_equal 24.hours.to_i, @row.fulfillment["completion_remaining_seconds"]
    assert_equal [ 1000, 28800 ], @row.service_refunds.pluck("amount_cents")
    reject_refund(@row, { version: version, requested_cents: 1 }, preview: true)
  end

  test "original payment keeps prior successful and unknown entries and limits only the new reservation" do
    finish_booking
    entries = [ [ "succeeded", 9000 ], [ "unknown", 3000 ] ].map do |status, amount|
      { status: status, amount_cents: amount, payment_no: @row.payment_no, refund_no: Payments.generate_number }
    end
    @row.update!(refund: { items: entries }, refunded: 9000, refund_status: "processing")
    done = @row.completed_at
    previous = @row.reload.refund_items
    offer = estimate(@row, MAX)
    assert_equal [ MAX, 29800, 9000, 3000, 17800, 17800, 17800, "limit" ],
      offer.values_at("requested_cents", "paid_cents", "refunded_cents", "reserved_cents", "ceiling_cents", "suggested_cents", "amount_cents", "basis")
    reject_refund(@row, application(offer).merge(requested_cents: MAX - 1))
    accept_refund(@row, offer)
    assert_equal previous, @row.refund_items.first(2)
    assert_equal [ done, 9000, "completed" ], @row.values_at(:completed_at, :refunded, :status)
    assert_equal "paused", @row.details.dig("commission", "status")
  end

  test "a paid segment has its own version, identity, receipt and history" do
    extra = finish_booking(extra: true)
    refute_equal version, extra.lock_version
    base = estimate(@row, 1000)
    offer = estimate(extra, 1000, app: @apps.last)
    reject_refund(extra, application(offer).merge(version: version), app: @apps.last)
    reject_refund(@row, application(base).merge(version: extra.lock_version))
    reject_refund(extra, application(base).merge(version: extra.lock_version))
    reject_refund(@row, application(offer).merge(version: version), app: @apps.last)
    reject_refund(extra, application(offer))
    accept_refund(extra, offer, app: @apps.last)
    assert_empty @row.reload.refund_items
    assert_equal 0, @row.refunded
    assert_equal "paused", extra.details.dig("commission", "status")
    assert_equal "pending", @row.details.dig("commission", "status")
    assert_history(extra)
    assert_history(@row)
    reject_refund(extra, application(offer), app: @apps.last)
    reject_refund(@row, application(base))
    final = estimate(extra, nil)
    assert_equal [ 5000, 1000, 4000, nil, "manual" ], final.values_at("paid_cents", "reserved_cents", "amount_cents", "suggested_cents", "basis")
    accept_refund(extra, final)
    before = extra.reload.attributes
    accept_refund(@row, estimate(@row, 24999))
    assert_equal before, extra.reload.attributes
  end

  test "a changed segment proof invalidates a confirmation even at the same version, figures and original transaction" do
    extra = finish_booking(extra: true)
    pending = { "kind" => "overtime", "status" => "unknown", "amount_cents" => 900, "applicant_id" => @buyer.id,
      "payment_no" => extra.payment_no, "transaction_no" => extra.payment["transaction_no"], "refund_no" => Payments.generate_number }
    extra.update!(refund: { items: [ pending ] }, refund_status: "processing")
    original = estimate(extra, 6000)
    extra.update_column(:payment, extra.payment.merge("evidence" => "updated"))
    current = estimate(extra, 6000)
    assert_equal original.except("confirmation"), current.except("confirmation")
    refute_equal original["confirmation"], current["confirmation"]
    reject_refund(extra, application(original))
    assert_equal [ "limit", 900, 4100 ], current.values_at("basis", "reserved_cents", "amount_cents")
    accept_refund(extra, current)
    assert_equal pending, extra.refund_items.first
    assert_empty @row.reload.refund_items
  end

  test "a partial segment uses the finding as reference, an unused segment reserves its whole payment even for one cent" do
    serving(cash: true)
    first = settle(reserve, setup: false)
    last = settle(reserve, setup: false)
    reject_refund(last, { version: last.lock_version, requested_cents: nil }, preview: true)
    travel_to first.scheduled_at
    enter(first)
    travel 10.minutes
    as_worker { Completion.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
    review(last, "unused")
    review(first, "partial")
    reject_refund(first, { version: first.reload.lock_version, requested_cents: nil }, preview: true)
    resolve_finding("extra", segment: first.id, refund: "35", commission: "20")
    resolve_finding("partial", refund: "125", commission: "95")
    unused = estimate(last, 1)
    assert_equal [ "unused", 1, 5000, 5000 ], unused.values_at("basis", "requested_cents", "amount_cents", "suggested_cents")
    reject_refund(last, application(unused).merge(requested_cents: nil))
    reject_refund(first, application(unused).merge(version: first.reload.lock_version))
    accept_refund(last, unused)
    assert_nil last.details["commission"]
    assert_empty first.reload.refund_items
    assert_empty @row.reload.refund_items
    accept_refund(first, estimate(first, 1000))
    partial = estimate(first, nil)
    assert_equal [ "agreed", 1000, 4000, 2500 ], partial.values_at("basis", "reserved_cents", "amount_cents", "suggested_cents")
    accept_refund(first, partial)
    base = estimate(@row, nil)
    assert_equal [ "partial", 0, 29800, 12500 ], base.values_at("basis", "reserved_cents", "amount_cents", "suggested_cents")
    accept_refund(@row, base)
  end

  test "another booking, a swapped segment and loosely typed linkage cannot locate the payment" do
    extra = finish_booking(extra: true)
    offer = estimate(extra, 100)
    other = record(@a, "another", service_version: @service.reload.lock_version, patient_id: @same.id,
      patient_version: @same.reload.lock_version, at: @at + 1.day)
    headers = auth
    [ [ extra.order_no, "refunds" ], [ other.order_no, route(extra) ], [ @row.order_no, "supplements/#{@row.order_no}/refunds" ],
      [ @row.order_no, "supplements/short/refunds" ], [ "01", route(extra) ] ].each do |number, action|
      post path(action, number: number), headers: headers, params: application(offer), as: :json
      assert_response :not_found
      assert_empty response.body
    end
    extra.update_column(:checkout, extra.checkout.merge("parent_id" => @row.id.to_s))
    post path(route(extra)), headers: headers, params: application(offer), as: :json
    assert_response :not_found
    assert_empty extra.reload.refund_items
    assert_empty @row.reload.refund_items
  end

  test "the active buyer, current app and write permission are required on all four routes" do
    extra = finish_booking(extra: true)
    headers = auth
    foreign = auth(@other)
    worker = auth(@worker, @apps.last)
    old = ENV["STARTER_DEMO_MODE"]
    [ @row, extra ].each do |row|
      body = application(estimate(row, 1234))
      [ [ route(row), body ], [ "#{route(row)}/preview", body.slice(:version, :requested_cents) ] ].each do |action, input|
        post path(action), params: input, as: :json
        assert_response :unauthorized
        post path(action, app: @apps.last), headers: headers, params: input, as: :json
        assert_response :unauthorized
        [ [ @apps.first, foreign ], [ @apps.last, worker ] ].each do |app, credentials|
          post path(action, app: app), headers: credentials, params: input, as: :json
          assert_response :not_found
          assert_empty response.body
        end
        ENV["STARTER_DEMO_MODE"] = "1"
        post path(action), headers: headers, params: input, as: :json
        assert_response :unprocessable_content
        assert_equal "demo_submission_blocked", response.parsed_body["code"]
        ENV["STARTER_DEMO_MODE"] = old
      end
    end
    revoked_body = application(estimate(extra, 1234))
    @identity.reload.update!(status: "disabled")
    post path(route(extra)), headers: headers, params: revoked_body, as: :json
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]
    @identity.update!(status: "active")
    post path(route(extra)), headers: headers, params: revoked_body, as: :json
    assert_response :unauthorized
    assert_empty extra.reload.refund_items
    assert_empty @row.reload.refund_items
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "only exact JSON accepts null or positive safe cents and requires the original confirmation and a private note" do
    extra = finish_booking(extra: true)
    headers = auth
    [ @row, extra ].each do |row|
      body = application(estimate(row, 1))
      preview = body.slice(:version, :requested_cents)
      [ body, preview.except(:requested_cents), preview.except(:version), preview.merge(ticket: "raw"),
        *[ -1, "1", 1.0, MAX + 1, nil ].map { |v| preview.merge(version: v) } ].each do |input|
        reject_refund(row, input, preview: true, status: :bad_request)
      end
      [ 0, -1, "1", 1.0, MAX + 1, true, [], {} ].each do |value|
        reject_refund(row, preview.merge(requested_cents: value), preview: true, status: :bad_request)
        reject_refund(row, body.merge(requested_cents: value), status: :bad_request)
      end
      [ { confirmation: "A" * 64 }, { confirmation: "e" * 63 }, { confirmation: [] }, { reason: nil }, { reason: " " },
        { reason: [] }, { ticket: "raw" }, { segment_number: extra.order_no }, { amount_cents: 2 }, { status: "approved" },
        { user_id: @buyer.id } ].each do |input|
        reject_refund(row, body.merge(input), status: :bad_request)
      end
      body.each_key { |key| reject_refund(row, body.except(key), status: :bad_request) }
      reject_refund(row, body.merge(confirmation: "f" * 64))
      reject_refund(row, body.merge(reason: "号码 123-4567"))
      reject_refund(row, body.merge(reason: "请" * 301))
      [ [ route(row), body ], [ "#{route(row)}/preview", preview ] ].each do |action, input|
        post path(action), headers: headers, params: input
        assert_response :bad_request
        post "#{path(action)}?version=1", headers: headers, params: input, as: :json
        assert_response :bad_request
        duplicate = input.to_json.sub("{", '{"requested_cents":2,')
        post path(action), headers: headers.merge("CONTENT_TYPE" => "application/json"), params: duplicate
        assert_response :bad_request
      end
      assert_empty row.reload.refund_items
    end
  end

  test "changed payment or stale version blocks both requests, even with a new version in the body" do
    extra = finish_booking(extra: true)
    [ @row, extra ].each do |row|
      body = application(estimate(row, 1200))
      payment = row.payment
      row.update_column(:payment, payment.merge("payer_id" => "wrong"))
      reject_refund(row, body)
      row.update_column(:payment, payment.merge("issue" => "cash"))
      reject_refund(row, body)
      row.update_column(:payment, payment.merge("transaction_no" => "420000000000000009999"))
      reject_refund(row, body)
      row.update_column(:payment, payment)
      row.update!(details: row.details.merge("changed" => true))
      reject_refund(row, body.slice(:version, :requested_cents), preview: true)
      reject_refund(row, body)
      reject_refund(row, body.merge(version: row.lock_version))
      assert_empty row.reload.refund_items
    end
  end

  test "invalid estimates cannot become confirmations" do
    extra = finish_booking(extra: true)
    [ [ Appointments::ServiceRefund, @row ], [ Appointments::OvertimeRefund, extra ] ].each do |flow, row|
      input = { version: row.reload.lock_version, requested_cents: 100 }
      [ { "amount_cents" => 101 }, { "paid_cents" => MAX + 1 }, { "suggested_cents" => 1.0 },
        { "reserved_cents" => -1 }, { "basis" => "other" }, { "ticket" => nil }, { "version" => input[:version] + 1 },
        { "requested_cents" => 100.0 } ].each do |bad|
        change_result(flow, :preview, ->(result) { result.merge(bad) }) do
          reject_refund(row, input, preview: true)
        end
      end
    end
  end

  test "failed audit, invalid receipt and divergent stored evidence roll back both orders and the completion pause" do
    extra = finish_booking(extra: true, confirm: false)
    [ [ Appointments::ServiceRefund, @row ], [ Appointments::OvertimeRefund, extra ] ].each do |flow, row|
      body = application(estimate(row, 1000))
      callback = ->(event) { raise Catalog::Error if event.action.in?(%w[appointment.service_refund appointment.extra_refund]) }
      begin
        Log.set_callback(:create, :before, callback)
        reject_refund(row, body)
      ensure
        Log.skip_callback(:create, :before, callback)
      end
      change_result(flow, :request!, ->(receipt) { receipt.merge("refund_no" => "wrong") }) { reject_refund(row, body) }
      [ { "identity_id" => -1 }, { "reason" => "corrupt" }, { "amount_cents" => 999 }, { "payment_no" => "wrong" } ].each do |fields|
        alter = lambda do |receipt|
          saved = Order.find(row.id)
          saved.refund_items.last.merge!(fields)
          saved.update_column(:refund, saved.refund)
          receipt
        end
        change_result(flow, :request!, alter) { reject_refund(row, body) }
      end
      assert_empty row.reload.refund_items
    end
    assert @row.reload.fulfillment["completion_due_at"]
  end

  private

  def change_result(flow, method, alter)
    original = flow.method(method)
    flow.define_singleton_method(method) { |*args, **kw| alter.call(original.call(*args, **kw)) }
    yield
  ensure
    flow.define_singleton_method(method, original)
  end

  def assert_history(row)
    get path(route(row)), headers: auth
    assert_response :ok
    assert_equal row.reload.refund_items.reverse.map { |item|
      item.slice("refund_no", "status").merge("requested_cents" => item["requested_cents"],
        "requested_at" => Time.iso8601(item["requested_at"]).utc.iso8601(3))
    }, response.parsed_body.fetch("items")
  end

  def finish_booking(extra: false, confirm: true)
    serving(cash: true)
    if extra
      segment = settle(reserve, setup: false)
      travel_to segment.scheduled_at
      enter(segment)
      travel 60.minutes
      finish(segment)
    else
      travel_to @at + 5.hours
    end
    as_worker { Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Completion.confirm!(@a, @row.id, version: version) if confirm
    @row.reload
    segment&.reload
  end

  def resolve_finding(decision, **options)
    Completion.handle!(@desk, @row.id, version: version, decision: decision, checks: %w[parties service],
      note: "已向双方核实履行情况", **options)
  end

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(action, app: @apps.first, number: @row.order_no) = "/api/apps/wechat/#{app.appid}/appointments/#{number}/#{action}"
  def route(row) = row == @row ? "refunds" : "supplements/#{row.order_no}/refunds"

  def application(offer)
    { version: offer["version"], requested_cents: offer["requested_cents"], confirmation: offer["confirmation"], reason: "  #{NOTE}  " }
  end

  def invoke_action(action, body, headers, app)
    post path(action, app: app), params: body, headers: headers, as: :json
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    response.parsed_body
  end

  def estimate(row, cents, app: @apps.first)
    headers = auth(@buyer, app)
    body = { version: row.reload.lock_version, requested_cents: cents }
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get path(route(row).sub(/refunds\z/, "refund_estimate"), app: app), params: body.slice(:requested_cents).compact, headers: headers
      assert_response :ok
      expected = response.parsed_body
      result = invoke_action("#{route(row)}/preview", body, headers, app)
      assert_equal expected, result.except("confirmation")
      assert_match(/\A[0-9a-f]{64}\z/, result["confirmation"])
      assert_equal 12, result.size
      result
    end
  end

  def accept_refund(row, offer, app: @apps.first)
    before = row.reload.values_at(:payment_no, :payment, :paid, :refunded)
    result = nil
    assert_no_difference([ "Fund.count", "PointOperation.count", "PassEntry.count", "MarketingEvent.count", "MembershipRecord.count" ]) do
      result = invoke_action(route(row), application(offer), auth(@buyer, app), app)
    end
    assert_equal %w[amount_cents number requested_at requested_cents segment_number status version], result.keys.sort
    assert_equal offer.values_at("number", "segment_number", "requested_cents", "amount_cents"),
      result.values_at("number", "segment_number", "requested_cents", "amount_cents")
    assert_equal "requested", result["status"]
    assert_operator result["version"], :>, offer["version"]
    assert_equal row.reload.lock_version, result["version"]
    assert_equal before, row.values_at(:payment_no, :payment, :paid, :refunded)
    item = row.refund_items.last
    assert_equal [ @buyer.id, UserApp.for_app(app).find_by!(user: @buyer).id, row.payment_no, row.payment["transaction_no"], offer["version"] ],
      item.values_at("applicant_id", "identity_id", "payment_no", "transaction_no", "version")
    assert_equal [ "requested", "manual", nil, nil, nil ], item.values_at("status", "decision", "approval", "attempted", "refunded_at")
    assert_equal Time.iso8601(item.fetch("requested_at")).utc.iso8601(3), result["requested_at"]
    flow = row == @row ? Appointments::ServiceRefund : Appointments::OvertimeRefund
    assert_equal NOTE, flow.reason_for(row, item)
    refute_includes row.refund.to_json, NOTE
    refute_includes Log.pluck(:details).to_json, NOTE
    result
  end

  def reject_refund(row, body, preview: false, app: @apps.first, status: :conflict)
    original = [ @row, row ].uniq.map { |order| order.reload.attributes }
    action = preview ? "#{route(row)}/preview" : route(row)
    assert_no_difference("Log.count") do
      post path(action, app: app), headers: auth(@buyer, app), params: body, as: :json
      assert_response status
      assert_equal %w[code message], response.parsed_body.keys.sort
      assert_equal status == :conflict ? "refund_unavailable" : "invalid_refund_request", response.parsed_body["code"]
    end
    assert_equal original, [ @row, row ].uniq.map { |order| order.reload.attributes }
  end
end
