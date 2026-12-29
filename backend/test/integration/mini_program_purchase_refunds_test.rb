require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class MiniProgramPurchaseRefundsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService
  include AppointmentRefundChannel

  setup do
    @sent = 0
    @version = "v3"
    @reference = "500000000000000000011"
    @admin = create_authorized_admin!(username: "purchase_manager", role: "super_admin")
  end

  test "a fee preserves the request amount and requires actual cash evidence even after verified success" do
    fee
    assert_empty history
    apply(900)
    assert_equal [ "fee", "requested", 900 ], history(@apps.last).sole
    decide(changes: { "amount" => "8.00" })
    assert_equal [ "fee", "approved", 900 ], history.sole
    send_once
    assert_equal [ "fee", "processing", 900 ], history.sole
    notice(receipt("SUCCESS"))
    assert_response :success
    assert_equal "cash", channel_item["issue"]
    assert_equal [ "fee", "unknown", 900 ], history.sole
    notice(receipt("SUCCESS", cash: 780))
    assert_response :success
    assert_equal [ "fee", "succeeded", 900 ], history.sole
    assert_equal 800, @row.reload.refunded
    assert_equal 1, @sent
    @row.update!(payment: @row.payment.merge("issue" => "mismatch"))
    assert_equal [ "fee", "unknown", 900 ], history.sole
  end

  test "reapplication after a verified fee closure retains the first attempt and same-second rejection" do
    fee
    apply
    decide("reject")
    apply(1000)
    decide
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal [ [ "fee", "failed", 1000 ], [ "fee", "rejected", nil ] ], history
    decide("reapply")
    assert_equal [ [ "fee", "requested", 1000 ], [ "fee", "failed", 1000 ], [ "fee", "rejected", nil ] ], history
    assert_equal 1, @sent
  end

  test "covered membership exit has no paid refund or channel, missing effect is not a confirmed exit" do
    fee("gold")
    publish(8900)
    fee("diamond")
    assert_equal 0, @row.paid
    apply
    assert_equal [ "fee_exit", "requested", nil ], history.sole
    decide
    assert_equal [ "fee_exit", "succeeded", nil ], history(@apps.last).sole
    assert_empty @row.reload.refunds
    replace_item("effect" => nil)
    assert_equal [ "fee_exit", "unknown", nil ], history.sole
  end

  test "the original pass buyer sees the refund across apps, the gift recipient does not" do
    sale(number: "KC2026121930002")
    assert_empty history
    token = Marketing::Passes.gift!(card: @row.pass_card, user: @buyer, number: "friend", deadline: 1.hour.from_now)
    Marketing::Passes.receive!(token: token, user: @other)
    apply
    assert_equal [ "pass", "requested", nil ], history.sole
    get path, headers: headers_for(@other)
    assert_response :not_found
    assert_empty response.body
    decide
    assert_equal [ "pass", "approved", nil ], history(@apps.last).sole
    send_once
    assert_equal [ "pass", "processing", nil ], history.sole
    notice(receipt("SUCCESS"))
    assert_response :success
    assert_equal [ "pass", "unknown", nil ], history.sole
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal [ "pass", "succeeded", nil ], history.sole
    assert_equal 1, @sent
    replace_item("payer_refund_cents" => nil)
    assert_equal [ "pass", "unknown", nil ], history.sole
  end

  test "pass refund request and rejected applications stay separate from a confirmed failure" do
    sale
    apply(9000)
    decide("reject")
    apply(10000)
    decide(changes: { "amount" => "100" })
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal [ [ "pass", "failed", 10000 ], [ "pass", "rejected", 9000 ] ], history
    replace_item("channel_state" => "ABNORMAL")
    assert_equal [ "pass", "unknown", 10000 ], history.first
  end

  test "a zero-cash pass separates an incomplete benefit action from its later restoration" do
    sale(covered: true)
    apply
    assert_equal [ "pass_benefit", "requested", nil ], history.sole
    coupon_id = @coupon.id
    callback = ->(coupon) { raise Marketing::Pending if coupon.id == coupon_id && coupon.state == "available" }
    Coupon.set_callback(:update, :before, callback)
    decide
    assert_equal [ "coupon" ], channel_item["follow_up"].keys
    assert_equal [ "pass_benefit", "pending", nil ], history.sole
    Coupon.skip_callback(:update, :before, callback)
    callback = nil
    decide("retry")
    assert_equal [ "pass_benefit", "succeeded", nil ], history.sole
    replace_item("applied" => {})
    assert_equal [ "pass_benefit", "unknown", nil ], history.sole
    assert_equal 0, @sent
  ensure
    Coupon.skip_callback(:update, :before, callback) if callback
  end

  test "a pass paid entirely with points reports actual restoration without inventing a cash amount" do
    Setting.find_or_initialize_by(key: "points").update!(settings: { "cap" => 100 })
    grant_points(90000)
    sale(points: true)
    apply
    decide
    assert_equal 90000, @buyer.reload.points
    assert_equal [ "pass_benefit", "succeeded", nil ], history.sole
    assert_equal "none", @row.reload.refund_status
  end

  test "neither endpoint accepts identity overrides, alternate owners, noncanonical ids or payment numbers" do
    fee
    verify_access
    sale(covered: true)
    verify_access
  end

  test "missing membership configuration does not cause an insert during a history read" do
    fee
    Setting.find_by!(key: "membership").update_column(:key, "absent_membership")
    own = headers_for(@buyer)
    assert_not Setting.exists?(key: "membership")
    assert_no_difference "Setting.count" do
      assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
        get path, headers: own
      end
      assert_response :conflict
      assert_equal "refund_mismatch", response.parsed_body["code"]
    end
    assert_not Setting.exists?(key: "membership")
    get path, headers: headers_for(@other)
    assert_response :not_found
  end

  test "malformed records do not leak the payment, reasoning or another purchase's application" do
    fee
    apply
    headers = headers_for(@buyer)
    original = channel_item
    [ { "kind" => "pass" }, { "status" => "paid" }, { "requested_at" => "bad" }, { "requested_cents" => -1 } ].each do |changes|
      replace_item(original.merge(changes))
      get path, headers: headers
      assert_response :conflict
      assert_equal "refund_mismatch", response.parsed_body["code"]
      assert_not_includes response.body, @number
    end
    [ { "applicant_id" => @other.id }, { "transaction_no" => "different" }, { "reason" => "wrong" } ].each do |changes|
      replace_item(original.merge(changes))
      get path, headers: headers
      assert_response :not_found
      assert_empty response.body
    end
  end

  private

  def publish(price)
    levels = %w[silver gold diamond].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[银卡 金卡 钻石][i], "enabled" => true, "rank" => i + 1,
        "auto" => true, "count" => i + 1, "amount" => (i + 1) * 5000,
        "plan" => "plan-#{code}", "price" => [ 3900, 9900, price ][i] }
    end
    Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version,
      basis: Memberships.policy.default_basis, mode: "difference", levels: levels, reason: "调整")
  end

  def fee(level = "silver")
    publish(19900) unless @row
    quote = MembershipFees::Purchase.quote(@a, level)
    @row = MembershipFees::Purchase.confirm!(@a, ticket: quote["ticket"])
    pay(MembershipFees::Checkout) unless @row.cents.zero?
  end

  def sale(points: false, covered: false, number: BusinessNumber.generate)
    group = { title: "门诊", items: [ @service.code ], units: 3,
      names: { @service.code => @service.name }, durations: { @service.code => @service.duration } }
    offer = MarketingOffer.create!(name: "安心门诊卡", kind: "plan", enabled: true, terms: {
      groups: { office: group }, price: 90000, activation: "first", gift: true, days: 90, activate_days: 30, redeem: true })
    if covered
      @coupon = Coupon.create!(user: @buyer, app: @mini_program, state: "available", source: "claim",
        marketing_offer: MarketingOffer.create!(name: "购卡礼遇", kind: "coupon", enabled: true, terms: {}),
        starts_at: 1.day.ago, expires_at: 2.days.from_now,
        snapshot: { name: "购卡礼遇", scope: "plans", plans: [ offer.id ], minimum: 0, discount: 90000, points: true })
    end
    options = { offer: offer, user: @buyer, use_points: points, coupon: @coupon }
    @row = Marketing::Passes.reserve!(**options, app: @mini_program, number: number, version: offer.lock_version,
      expected: Marketing::Passes.price(**options), deadline: 30.minutes.from_now)
    if @row.payable.zero?
      Marketing::Passes.settle!(purchase: @row, outcome: "paid", cents: 0, paid_at: Time.current)
      @row.reload
    else
      pay(PassSales::Checkout)
    end
  end

  def pay(checkout)
    generate_payment_keys
    configure(@version)
    stub_wechat(@version, :post, "/v3/pay/transactions/jsapi") { { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay" } }
    checkout.new(@a, http: HttpConnection).checkout!(@row.id, client_ip: "127.0.0.1")
    travel 2.seconds
    notify(@row.reload, data(@row))
    assert_response :success
    @row.reload
  end

  def fee? = @row.is_a?(MembershipRecord)
  def channel_item = @row.reload.refund_items.find { |r| r["refund_no"] == @number }

  def replace_item(changes)
    channel_item.merge!(changes)
    @row.update_column(:refund, @row.refund)
  end

  def apply(amount = nil)
    flow = fee? ? MembershipFees::Request : PassSales::Request
    options = fee? ? { intent: "end" } : { action: amount ? "keep" : "void" }
    quote = flow.preview(@b, @row.id, **options, requested_cents: amount)
    @number = flow.request!(@b, @row.id, ticket: quote.fetch("ticket"), reason: "后续安排有变").fetch("refund_no")
  end

  def decide(decision = "approve", changes: {})
    flow = fee? ? MembershipFees::Review : PassSales::Review
    changes = changes.merge("party" => "user") if !fee? && decision == "approve"
    options = { number: @number, decision: decision, changes: changes }
    quote = flow.preview(@desk, @row.id, **options)
    flow.decide!(@desk, @row.id, ticket: quote.ticket, note: "已核原购买记录", **options)
    return unless decision == "approve" && @row.paid.positive?
    @amount = channel_item.fetch("amount_cents")
    execution = fee? ? MembershipFees::Execution : PassSales::Execution
    @runner = execution.new(@row.id, refund_no: @number, http: HttpConnection)
  end

  def headers_for(user, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(app = @apps.first, id = @row.id)
    type = fee? ? "membership_purchases" : "pass_purchases"
    "/api/apps/wechat/#{app.appid}/#{type}/#{id}/refunds"
  end

  def verify_access
    headers = headers_for(@buyer)
    get path
    assert_response :unauthorized
    get path, headers: headers_for(@buyer, @apps.last)
    assert_response :unauthorized
    get path, headers: headers_for(@other)
    assert_response :not_found
    assert_empty response.body
    get path, headers: headers, params: { user_id: @other.id }
    assert_response :bad_request
    assert_equal "invalid_query", response.parsed_body["code"]
    get path, headers: headers, env: { "RAW_POST_DATA" => '{"id":1}' }
    assert_response :bad_request
    [ "0", "01", "9007199254740992", @row.payment_no, "abc" ].compact.each do |other|
      get path(@apps.first, other), headers: headers
      assert_response :not_found
      assert_empty response.body
    end
  end

  def history(app = @apps.first)
    headers = headers_for(@buyer, app)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get path(app), headers: headers
      assert_response :ok
    end
    assert_includes response.headers["Cache-Control"], "no-store"
    data = response.parsed_body
    assert_equal %w[id items number], data.keys.sort
    assert_equal [ @row.id, @row.number ], data.values_at("id", "number")
    data.fetch("items").map do |item|
      assert_equal %w[kind requested_at requested_cents status], item.keys.sort
      assert_equal Time.iso8601(item["requested_at"]).utc.iso8601(3), item["requested_at"]
      item.values_at("kind", "status", "requested_cents")
    end
  end
end
