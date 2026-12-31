require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_buyer_refund"

class MiniProgramAppointmentRefundsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentBuyerRefund

  test "service history keeps the requested amount and original buyer separate from approval and settlement" do
    completed_service
    assert_empty history
    first = claim(6000)
    second = claim(3500)
    expected = [ [ second, 3500, "requested" ], [ first, 6000, "requested" ] ]
    assert_equal expected, summary(history(app: @apps.last))
    assert_nil response.parsed_body.fetch("cancellation")
    review(first, amount: "41.01")
    assert_equal "approved", history.last["status"]
    send_once
    assert_equal "processing", history.last["status"]
    settle_cash(nil)
    assert_equal "cash", channel_item["issue"]
    assert_equal "unknown", history.last["status"]
    settle_cash(4000)
    expected.last[2] = "succeeded"
    assert_equal expected, summary(history)
    assert_equal 4101, @row.reload.refunded
    assert_equal 1, @sent
  end

  test "a rejection, an unresolved channel result, a verified closure and a new application stay distinct" do
    completed_service
    denied = claim(nil)
    assert_equal [ [ denied, nil, "requested" ] ], summary(history)
    review(denied, decision: "reject")
    failed = claim(5100)
    review(failed)
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_equal %w[unknown rejected], history.pluck("status")
    lookup { receipt("ABNORMAL") }
    @runner.run!
    assert_equal %w[unknown rejected], history.pluck("status")
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal %w[failed rejected], history.pluck("status")
    assert_equal 0, @row.reload.refunded
    Appointments::ServiceRefundExecution.follow_up!(@desk, @row.id, version: version, refund_no: failed, action: "service_reapply")
    results = history
    assert_equal %w[requested failed rejected], results.pluck("status")
    assert_equal [ failed, denied ], results.drop(1).pluck("refund_no")
    assert_equal 3, results.pluck("refund_no").uniq.size
    assert_equal 1, @sent
  end

  test "a supplement refund belongs to its original and segment, never the base payment" do
    used_extra
    assert_empty history
    assert_equal [ [ @number, 2001, "requested" ] ], summary(history(segment: @row, app: @apps.last))
    approve_extra
    assert_equal "approved", history(segment: @row).sole["status"]
    send_once
    assert_equal "processing", history(segment: @row).sole["status"]
    settle_cash(nil)
    assert_equal "unknown", history(segment: @row).sole["status"]
    settle_cash(1980)
    assert_equal [ [ @number, 2001, "succeeded" ] ], summary(history(segment: @row))
    assert_equal 1, @sent
    assert_empty history

    headers = headers_for(@buyer, @apps.first)
    other = record(@a, "other-order", service_version: @service.reload.lock_version, patient_id: @same.id,
      patient_version: @same.reload.lock_version, at: @at + 1.day)
    [ path(@row.order_no), path(@row.order_no, @parent.order_no), path(@parent.order_no, @parent.order_no),
      path(other.order_no, @row.order_no) ].each do |url|
      get url, headers: headers
      assert_response :not_found
      assert_empty response.body
    end
    @row.update_column(:checkout, @row.reload.checkout.merge("parent_id" => @parent.id.to_s))
    get path(@parent.order_no, @row.order_no), headers: headers
    assert_response :not_found
  end

  test "a closed supplement must have a confirmed terminal receipt without refunded cash" do
    used_extra
    approve_extra
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal "failed", history(segment: @row).sole["status"]
    assert_equal 0, @row.reload.refunded
    replace_refund("payer_refund_cents" => 500)
    assert_equal "unknown", history(segment: @row).sole["status"]
  end

  test "a receipt with an issue does not promise successful cash, independent commission work does not erase it" do
    completed_service
    review(claim(15000), commission: "100")
    send_once
    @row.reload.details["commission"]["status"] = "paid"
    @row.update_column(:details, @row.details)
    settle_cash(@amount)
    assert_includes channel_item.fetch("follow_up"), "commission"
    assert_equal "succeeded", history.sole["status"]
    Appointments::ServiceRefundReceipt.flag(@row.payment_no, @number, "mismatch")
    assert_equal "unknown", history.sole["status"]
  end

  test "only the current owner may read either route and cannot override it through query or body" do
    used_extra
    own = headers_for(@buyer, @apps.first)
    other = headers_for(@other, @apps.first)
    wrong = headers_for(@buyer, @apps.last)
    [ path(@parent.order_no), path(@parent.order_no, @row.order_no) ].each do |url|
      get url
      assert_response :unauthorized
      get url, headers: wrong
      assert_response :unauthorized
      get url, headers: other
      assert_response :not_found
      assert_empty response.body
      get url, headers: own, params: { user_id: @other.id }
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
      get url, headers: own, env: { "RAW_POST_DATA" => '{"segment_number":1}' }
      assert_response :bad_request
    end
    [ path("abc"), path(@parent.order_no, "short") ].each do |url|
      get url, headers: own
      assert_response :not_found
    end
  end

  test "cancellation refunds do not masquerade as base service applications" do
    paid_order
    cancel_order
    assert @number
    assert_cancellation "requested", @row.paid
  end

  test "a cancelled paid booking reports cash only from a verified receipt, not from approval" do
    paid_order
    cancel_order
    paid = @row.paid
    approve_cancellation
    assert_cancellation "approved", paid
    send_once
    assert_cancellation "processing", paid
    settle_cash(nil)
    assert_equal "cash", channel_item["issue"]
    assert_cancellation "unknown", paid
    settle_cash(paid - 10)
    assert_cancellation "succeeded", paid, refunded: paid - 10
    [ @row.payment_no, @row.payment["transaction_no"], @reference ].each { |secret| refute_includes response.body, secret }
    replace_refund("payer_refund_cents" => 0)
    assert_cancellation "succeeded", paid, refunded: 0
    replace_refund("payer_refund_cents" => nil)
    assert_cancellation "unknown", paid
    assert_equal 1, @sent
  end

  test "a channel timeout stays unknown, and a reapplication replaces the closed attempt" do
    paid_order
    cancel_order
    paid = @row.paid
    approve_cancellation
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_cancellation "unknown", paid
    notice(receipt("CLOSED"))
    assert_response :success
    assert_cancellation "failed", paid
    prior = @number
    Appointments::RefundExecution.follow_up!(@desk, @row.id, version: version, refund_no: prior, action: "reapply")
    @number = @row.reload.cancellation_request.fetch("refund_no")
    refute_equal prior, @number
    assert_cancellation "requested", paid
  end

  test "a cancellation without cash reports no refund record" do
    @parent = @row = booked
    cancel_order
    assert_empty history
    assert_nil response.parsed_body.fetch("cancellation")
  end

  test "another pending refund does not stand in for the cancellation reservation" do
    paid_order
    prior = { "payment_no" => @row.payment_no, "refund_no" => Payments.generate_number, "amount_cents" => 1000, "status" => "unknown" }
    @row.update!(refund_status: "processing", refund: { items: [ prior ] })
    cancel_order
    assert_nil @number
    assert_empty history
    assert_nil response.parsed_body.fetch("cancellation")
  end

  test "only the buyer reads a cancellation refund, and mismatched records are withheld" do
    paid_order
    cancel_order
    get path(@parent.order_no)
    assert_response :unauthorized
    get path(@parent.order_no), headers: headers_for(@other, @apps.first)
    assert_response :not_found
    assert_empty response.body
    replace_refund("requested_cents" => 2**53)
    get path(@parent.order_no), headers: headers_for(@buyer, @apps.first)
    assert_response :conflict
    assert_equal "refund_mismatch", response.parsed_body["code"]
    replace_refund("requested_cents" => @row.paid, "transaction_no" => "different")
    get path(@parent.order_no), headers: headers_for(@buyer, @apps.first)
    assert_response :not_found
    assert_empty response.body
  end

  test "malformed requests and missing settlement evidence do not manufacture a final outcome" do
    completed_service
    review(claim(8200))
    send_once
    settle_cash(8100)
    assert_equal "succeeded", history.sole["status"]
    replace_refund("payer_refund_cents" => nil)
    assert_equal "unknown", history.sole["status"]
    replace_refund("requested_cents" => 2**53)
    get path(@parent.order_no), headers: headers_for(@buyer, @apps.first)
    assert_response :conflict
    assert_equal "refund_mismatch", response.parsed_body["code"]
    replace_refund("requested_cents" => 8200, "transaction_no" => "different")
    get path(@parent.order_no), headers: headers_for(@buyer, @apps.first)
    assert_response :not_found
  end

  private

  def replace_refund(changes)
    @row.reload.refund_items.sole.merge!(changes)
    @row.update_column(:refund, @row.refund)
  end

  def headers_for(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(number, segment = nil, app: @apps.first)
    return api_mini_program_appointment_refunds_path(app.appid, number) unless segment
    api_mini_program_appointment_supplement_refunds_path(app.appid, number, segment)
  end

  def history(segment: nil, app: @apps.first)
    headers = headers_for(@buyer, app)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b|COUNT\(\*\) FROM "orders"/i) do
      get path(@parent.order_no, segment&.order_no, app: app), headers: headers
      assert_response :ok
    end
    assert_includes response.headers["Cache-Control"], "no-store"
    data = response.parsed_body
    assert_equal segment ? %w[items number segment_number] : %w[cancellation items number segment_number], data.keys.sort
    assert_equal [ @parent.order_no, segment&.order_no ], data.values_at("number", "segment_number")
    data.fetch("items").each do |item|
      assert_equal %w[refund_no requested_at requested_cents status], item.keys.sort
      assert_match Payments::NUMBER, item.fetch("refund_no")
      assert_equal Time.iso8601(item["requested_at"]).utc.iso8601(3), item["requested_at"]
    end
  end

  def summary(items) = items.map { |item| item.values_at("refund_no", "requested_cents", "status") }

  def assert_cancellation(status, amount, refunded: nil)
    assert_empty history
    assert_equal({ "refund_no" => @number, "status" => status, "requested_cents" => amount, "refunded_cents" => refunded },
      response.parsed_body["cancellation"])
  end
end
