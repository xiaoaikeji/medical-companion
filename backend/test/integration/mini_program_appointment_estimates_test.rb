require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_buyer_refund"

class MiniProgramAppointmentEstimatesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentBuyerRefund

  test "repeated previews keep the same version, do not reserve funds and expose no submission proof" do
    completed_service
    before = @parent.attributes
    cash = estimate
    assert_equal [ 29800, 0, 0, 29800, nil, 29800, nil, "manual" ], amounts(cash)
    assert_equal cash, estimate(app: @apps.last)
    assert_equal [ 29800, 0, 0, 29800, 1, 1, 1, "request" ], amounts(estimate(cents: 1))
    max = 9_007_199_254_740_991
    assert_equal [ 29800, 0, 0, 29800, max, 29800, 29800, "limit" ], amounts(estimate(cents: max))
    assert_equal before, @parent.reload.attributes
    assert_equal 0, @sent
  end

  test "settled amounts and new reservations reduce the same original limit exactly once" do
    completed_service
    review(claim(9000))
    send_once
    settle_cash(8950)
    assert_equal [ 29800, 9000, 0, 20800, 24999, 20800, 20800, "limit" ], amounts(estimate(cents: 24999))
    claim(3000)
    assert_equal [ 29800, 9000, 3000, 17800, 2500, 2500, 2500, "request" ], amounts(estimate(cents: 2500))
    claim(nil)
    unavailable
    assert_equal 1, @sent
  end

  test "an unknown result remains reserved while missing cash proof requires reconciliation" do
    completed_service
    review(claim(5100))
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_equal %w[processing unknown], channel_item.values_at("status", "issue")
    assert_equal [ 29800, 0, 5100, 24700, nil, 24700, nil, "manual" ], amounts(estimate)
    settle_cash(nil)
    assert_equal "cash", channel_item["issue"]
    unavailable
    assert_equal 1, @sent
  end

  test "a pending confirmation can be estimated without starting a dispute or pausing the deadline" do
    serving(cash: true)
    @parent = @row
    unavailable
    travel_to @at + 5.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    stamp = @row.reload.fulfillment.fetch("completion_due_at")
    assert_equal "request", estimate(cents: 1000)["basis"]
    assert_equal stamp, @row.reload.fulfillment["completion_due_at"]
    assert_empty @row.refund_items
  end

  test "partial service preserves the remaining agreed reference and the distinct maximum" do
    serving(cash: true)
    @parent = @row
    travel 2.hours
    interrupt
    unavailable
    resolve_service("partial", refund: "125", commission: "120")
    claim(3000)
    assert_equal [ 29800, 0, 3000, 26800, nil, 26800, 9500, "partial" ], amounts(estimate)
    assert_equal [ 29800, 0, 3000, 26800, 4000, 4000, 4000, "request" ], amounts(estimate(cents: 4000))
  end

  test "a fully used segment holds only its own cash and its own version" do
    used_extra
    unavailable
    manual = estimate(segment: @row, app: @apps.last)
    assert_equal [ 5000, 0, 2001, 2999, nil, 2999, nil, "manual" ], amounts(manual)
    assert_equal manual, estimate(segment: @row)
    assert_equal [ 5000, 0, 2001, 2999, 1500, 1500, 1500, "request" ], amounts(estimate(segment: @row, cents: 1500))
    approve_extra
    send_once
    settle_cash(nil)
    unavailable(@row)
    settle_cash(1980)
    assert_equal [ 5000, 2001, 0, 2999, 5000, 2999, 2999, "limit" ], amounts(estimate(segment: @row, cents: 5000))
    assert_equal 1, @sent
  end

  test "original, partially used and unused segments keep separate amounts and references" do
    serving(cash: true)
    @parent = @row
    first = settle(reserve, setup: false)
    last = settle(reserve, setup: false)
    unavailable(last)
    travel_to first.scheduled_at
    enter(first)
    travel 10.minutes
    interrupt
    review_segment(last, "unused")
    review_segment(first, "partial")
    unavailable(first)
    resolve_service("extra", segment: first.id, refund: "35", commission: "20")
    resolve_service("partial", refund: "0", commission: "95")
    assert_equal [ 5000, 0, 0, 5000, nil, 5000, 3500, "agreed" ], amounts(estimate(segment: first))
    assert_equal [ 5000, 0, 0, 5000, 1, 5000, 5000, "unused" ], amounts(estimate(segment: last, cents: 1))
    assert_equal [ 29800, 0, 0, 29800, nil, 29800, nil, "manual" ], amounts(estimate)
    assert_empty first.reload.refund_items
    assert_empty last.reload.refund_items
    assert_empty @parent.reload.refund_items
  end

  test "a segment cannot substitute for the original or move to another booking of the same owner" do
    used_extra
    other = record(@a, "other-order", service_version: @service.reload.lock_version, patient_id: @same.id,
      patient_version: @same.reload.lock_version, at: @at + 1.day)
    headers = auth
    [ path(@row.order_no), path(@row.order_no, @parent.order_no), path(@parent.order_no, @parent.order_no),
      path(other.order_no, @row.order_no), path("short"), path(@parent.order_no, "short") ].each do |url|
      get url, headers: headers
      assert_response :not_found
      assert_empty response.body
    end
    @row.update_column(:checkout, @row.reload.checkout.merge("parent_id" => @parent.id.to_s))
    get path(@parent.order_no, @row.order_no), headers: headers
    assert_response :not_found
  end

  test "both estimates require an active app-bound buyer session" do
    used_extra
    other = auth(@other)
    worker = auth(@worker, @apps.last)
    wrong = auth(@buyer, @apps.last)
    [ nil, @row.order_no ].each do |number|
      url = path(@parent.order_no, number)
      get url
      assert_response :unauthorized
      get url, headers: wrong
      assert_response :unauthorized
      get url, headers: other
      assert_response :not_found
      assert_empty response.body
      get path(@parent.order_no, number, app: @apps.last), headers: worker
      assert_response :not_found
      assert_empty response.body
    end
  end

  test "no implicit zero, unsafe amount, duplicate, array, unrelated field or body is accepted" do
    used_extra
    headers = auth
    invalid = [ "requested_cents", "requested_cents=", "requested_cents=0", "requested_cents=-1", "requested_cents=01",
      "requested_cents=1.5", "requested_cents=1e3", "requested_cents=+1", "requested_cents=9007199254740992",
      "requested_cents=1&requested_cents=2", "requested_cents=2&%72equested_cents=2", "requested_cents%5B%5D=1",
      "requested_cents=1&user_id=3", "segment_number=123456789012" ]
    [ path(@parent.order_no), path(@parent.order_no, @row.order_no) ].each do |url|
      invalid.each do |query|
        get "#{url}?#{query}", headers: headers
        assert_response :bad_request, query
        assert_equal "invalid_query", response.parsed_body["code"]
      end
      get url, headers: headers, env: { "RAW_POST_DATA" => '{"requested_cents":1}' }
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
    end
  end

  test "cancellations are never quoted as post-service refunds" do
    paid_order
    cancel_order
    unavailable
  end

  test "the receipt and current payer identity must reconcile before any number is returned" do
    completed_service
    original = @row.payment
    @row.update_column(:payment, original.merge("issue" => "cash"))
    unavailable
    @row.update_column(:payment, original.merge("payer_id" => "mismatch"))
    unavailable
  end

  private

  def auth(user = @buyer, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(number, segment = nil, app: @apps.first)
    base = "/api/apps/wechat/#{app.appid}/appointments/#{number}"
    segment ? "#{base}/supplements/#{segment}/refund_estimate" : "#{base}/refund_estimate"
  end

  def estimate(segment: nil, cents: nil, app: @apps.first)
    headers = auth(@buyer, app)
    params = cents ? { requested_cents: cents } : {}
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get path(@parent.order_no, segment&.order_no, app: app), headers: headers, params: params
      assert_response :ok
    end
    assert_includes response.headers["Cache-Control"], "no-store"
    body = response.parsed_body
    expected = %w[amount_cents basis ceiling_cents number paid_cents refunded_cents requested_cents reserved_cents
      segment_number suggested_cents version]
    assert_equal expected, body.keys.sort
    assert_equal [ @parent.order_no, segment&.order_no, (segment || @parent).reload.lock_version ],
      body.values_at("number", "segment_number", "version")
    assert_equal body["paid_cents"] - body["refunded_cents"] - body["reserved_cents"], body["ceiling_cents"]
    body
  end

  def amounts(body)
    body.values_at("paid_cents", "refunded_cents", "reserved_cents", "ceiling_cents", "requested_cents",
      "amount_cents", "suggested_cents", "basis")
  end

  def unavailable(segment = nil)
    headers = auth
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get path(@parent.order_no, segment&.order_no), headers: headers
      assert_response :conflict
      assert_equal %w[code message], response.parsed_body.keys.sort
      assert_equal "estimate_unavailable", response.parsed_body["code"]
    end
  end

  def interrupt
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
  end

  def review_segment(row, decision)
    Appointments::OvertimeReview.record!(@desk, @row.id, version: version, segment: row.id, decision: decision,
      checks: %w[usage receipt], note: "已向双方核实实际服务情况与交易")
  end

  def resolve_service(decision, **options)
    Flow.handle!(@desk, @row.id, version: version, decision: decision, checks: %w[parties service],
      note: "已向双方核对实际情况", **options)
  end
end
