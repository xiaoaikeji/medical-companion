require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class MiniProgramAppointmentBenefitsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService

  Benefits = Appointments::BenefitRequest
  Passes = Appointments::PassReturn
  NOTE = "已同双方核对门诊陪同情况"

  test "pending restoration reports only the applied credit and retry does not credit it twice" do
    complete_with_points
    assert_empty history(:benefit_requests)
    claim(Benefits)
    assert_equal [ "requested", nil, nil ], result
    coupon_id = @row.checkout.fetch("coupon_id")
    callback = ->(coupon) { raise Marketing::Pending if coupon.id == coupon_id && coupon.state == "available" }
    Coupon.set_callback(:update, :before, callback)
    decide
    assert_equal [ "pending", 5000, nil ], result
    Coupon.skip_callback(:update, :before, callback)
    callback = nil
    decide("retry")
    assert_equal [ "succeeded", 5000, "return" ], result
    assert_equal 1, PointOperation.where(user: @buyer, kind: "return").count
    assert_equal 5000, @buyer.reload.points
    assert_empty history(:pass_returns)
  ensure
    Coupon.skip_callback(:update, :before, callback) if callback
  end

  test "expired coupon reissue stays distinct from rejection and never reports a points credit" do
    complete(booked)
    claim(Benefits)
    decide("reject")
    assert_equal [ "rejected", nil, nil ], result
    claim(Benefits)
    assert_equal %w[requested rejected], history(:benefit_requests).pluck("status")
    travel 3.days
    decide("approve", { "party" => "platform" })
    items = history(:benefit_requests, app: @apps.last)
    assert_equal [ [ "succeeded", nil, "reissue" ], [ "rejected", nil, nil ] ], items.map { |entry| entry.values_at("status", "credited", "coupon") }
    assert_empty PointOperation.where(user: @buyer, kind: "return")
  end

  test "a discarded share credits zero instead of a missing result" do
    complete_with_points(expiring: true)
    travel 3.days
    claim(Benefits)
    decide("approve", { "party" => "user", "return_points" => "1000" })
    travel 8.days
    claim(Benefits)
    decide("approve", { "party" => "user", "return_points" => "1000" })
    assert_equal [ 0, 1000 ], history(:benefit_requests).pluck("credited")
  end

  test "pass returns show only the booked plan and group, retaining earlier rejected records" do
    card = pass_card
    complete(booked(card: card))
    assert_empty history(:pass_returns)
    claim(Passes)
    item = history(:pass_returns).sole
    assert_equal [ "门诊关怀卡", "门诊陪同", "requested" ], item.values_at("name", "group", "status")
    decide("reject")
    assert_equal [ "rejected" ], history(:pass_returns).pluck("status")
    claim(Passes)
    assert_equal %w[requested rejected], history(:pass_returns).pluck("status")
    decide
    assert_equal %w[succeeded rejected], history(:pass_returns, app: @apps.last).pluck("status")
    assert_equal({ "office" => 1 }, card.reload.remaining)
    assert_empty history(:benefit_requests)
    assert_empty @row.reload.refund_items
  end

  test "another appointment of the same buyer cannot import the first application" do
    complete(booked)
    claim(Benefits)
    first = @row.reload
    @at += 6.hours
    @row = booked(key: "second", at: @at)
    assert_empty history(:benefit_requests)
    @row.update_column(:details, @row.details.merge("benefit_review" => first.details.fetch("benefit_review")))
    get path(:benefit_requests), headers: headers_for(@buyer)
    assert_response :not_found
    assert_empty response.body
  end

  test "both histories reject impersonation, workers, invalid tokens, extra input and supplement numbers" do
    serving
    supplement = reserve
    own = headers_for(@buyer)
    foreign = headers_for(@other)
    worker = headers_for(@worker, @apps.last)
    wrong_app = headers_for(@buyer, @apps.last)
    %i[benefit_requests pass_returns].each do |kind|
      url = path(kind)
      get url
      assert_response :unauthorized
      get url, headers: wrong_app
      assert_response :unauthorized
      get url, headers: foreign
      assert_response :not_found
      assert_empty response.body
      get path(kind, app: @apps.last), headers: worker
      assert_response :not_found
      assert_empty response.body
      get url, headers: own, params: { user_id: @other.id }
      assert_response :bad_request
      assert_equal "invalid_query", response.parsed_body["code"]
      get url, headers: own, env: { "RAW_POST_DATA" => '{"number": "000000000001"}' }
      assert_response :bad_request
      [ "invalid", supplement.order_no ].each do |number|
        get path(kind, number: number), headers: own
        assert_response :not_found
        assert_empty response.body
      end
    end
  end

  test "invalid or unverified records fail closed without internal reasons" do
    complete(booked)
    claim(Benefits)
    decide
    row = @row.reload.benefit_reviews.sole
    [ { "status" => "rejected" }, { "reviewed_at" => nil }, { "requested_at" => "yesterday" },
      { "applied" => {} }, { "applied" => { "points" => { "credited" => -1 } } },
      { "applied" => { "coupon" => { "action" => "invalid" } } } ].each do |invalid|
      @row.details["benefit_review"]["items"] = [ row.merge(invalid) ]
      @row.update_column(:details, @row.details)
      assert_mismatch(:benefit_requests)
    end
    @row.details["benefit_review"]["items"] = [ row.merge("reason" => "invalid") ]
    @row.update_column(:details, @row.details)
    get path(:benefit_requests), headers: headers_for(@buyer)
    assert_response :not_found
    assert_empty response.body
  end

  test "the pass return does not inherit benefit-only states, expose empty labels or repeat a request" do
    complete(booked(card: pass_card))
    claim(Passes)
    row = @row.reload.pass_returns.sole
    [ [ row.merge("name" => " ") ], [ row.merge("group" => 1) ], [ row, row ],
      [ row.merge("status" => "pending", "reviewed_at" => row["requested_at"]) ] ].each do |invalid|
      @row.details["redemption"]["items"] = invalid
      @row.update_column(:details, @row.details)
      assert_mismatch(:pass_returns)
    end
  end

  private

  def complete_with_points(expiring: false)
    @service.update!(rules: @service.rules.merge("points" => { "redeem" => true, "cap" => 100, "per_yuan" => 100, "reward" => 1 }))
    args = { key: "benefit", values: @values.merge(at: @at, service_version: @service.lock_version, requested_taker_id: @taker.id) }
    if expiring
      Points::Ledger.new(@buyer).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex,
        app: @apps.first, amount: 2000, days: 2, remark: "陪诊赠分")
      grant_points(27800)
      choice = { choice: "none" }
    else
      grant_points(5000)
      choice = { choice: "coupon", coupon_id: voucher(24800).id }
    end
    ticket = @intake.preview(**args, **choice, use_points: true).ticket
    row = @intake.record!(**args, ticket: ticket)
    @pay.cover!(row.id, ticket: ticket)
    Appointments::Dispatch.direct!(row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: row.id, **current(row.reload), answer: :accept) }
    complete(row)
  end

  def complete(order)
    @row = order
    begin_service
    travel 4.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Appointments::Completion.confirm!(@b, @row.id, version: version)
    @row.reload
  end

  def claim(flow)
    @review = flow == Benefits ? Appointments::BenefitReview : Appointments::PassReturnReview
    ticket = flow.preview(@a, @row.id).fetch("ticket")
    @number = flow.request!(@b, @row.id, ticket: ticket, reason: NOTE).fetch("number")
  end

  def decide(decision = "approve", changes = {})
    args = { number: @number, decision: decision, changes: changes }
    quote = @review.preview(@desk, @row.id, **args)
    @review.decide!(@desk, @row.id, **args, ticket: quote.ticket, note: decision == "retry" ? nil : NOTE)
  end

  def headers_for(user, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(kind, app: @apps.first, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/#{kind}"
  end

  def result = history(:benefit_requests).sole.values_at("status", "credited", "coupon")

  def assert_mismatch(kind)
    get path(kind), headers: headers_for(@buyer)
    assert_response :conflict
    assert_equal "benefit_mismatch", response.parsed_body["code"]
    assert_not_includes response.body, @number
  end

  def history(kind, app: @apps.first)
    headers = headers_for(@buyer, app)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b|COUNT\(\*\) FROM "orders"/i) do
      get path(kind, app: app), headers: headers
      assert_response :ok
    end
    assert_includes response.headers["Cache-Control"], "no-store"
    data = response.parsed_body
    assert_equal %w[items number], data.keys.sort
    assert_equal @row.order_no, data.fetch("number")
    expected = kind == :benefit_requests ? %w[coupon credited requested_at reviewed_at status] : %w[group name requested_at reviewed_at status]
    data.fetch("items").each do |item|
      assert_equal expected, item.keys.sort
      assert_equal Time.iso8601(item["requested_at"]).utc.iso8601(3), item["requested_at"]
      if item["status"] == "requested"
        assert_nil item["reviewed_at"]
      else
        assert_equal Time.iso8601(item["reviewed_at"]).utc.iso8601(3), item["reviewed_at"]
      end
    end
  end
end
