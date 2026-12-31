require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramPurchasePaymentsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService

  setup do
    @token = issue(@identity)
    @queries = 0
    @admin = create_authorized_admin!(username: "purchase_view", role: "super_admin")
  end

  test "the buyer can read an original fee before checkout without opening or closing a payment" do
    fee(checkout: false)
    assert_read_only { assert_equal [ "created", true ], check.values_at("state", "retry_allowed") }
    assert_nil @row.reload.payment_no
    assert_empty @row.payment
  end

  test "only a confirmed unpaid charge on the original number permits collection again" do
    sale
    payment_no = @row.payment_no
    original = @row.payment
    channel { data(@row, state: "USERPAYING") }
    assert_equal [ "reserved", false ], check.values_at("state", "retry_allowed")
    channel { data(@row, state: "NOTPAY") }
    assert_equal [ "reserved", true ], check.values_at("state", "retry_allowed")
    assert_equal payment_no, @row.reload.payment_no
    { { "prepay_outcome" => "rejected" } => "reserved", { "prepay_outcome" => "unknown" } => "reconcile",
      { "prepay_outcome" => "in_flight" } => "reconcile", { "closing" => true } => "reconcile" }.each do |change, state|
      @row.update!(payment: original.merge(change))
      assert_equal [ state, false ], check.values_at("state", "retry_allowed"), change.inspect
    end
  end

  test "an expired unsent sale no longer permits collection" do
    sale(checkout: false)
    assert_equal true, check["retry_allowed"]
    travel 1.hour
    assert_read_only { assert_equal [ "reserved", false ], check.values_at("state", "retry_allowed") }
    assert_equal 0, @queries
  end

  test "a pending fee is rechecked on the original number and activates only once" do
    fee
    packet = data(@row)
    channel { packet }
    assert_equal "active", check["state"]
    assert_read_only { assert_equal "active", check["state"] }
    assert_equal 1, @queries
    assert_equal 1, MembershipEvent.where(user: @buyer, action: "settle", number: @row.number).count
    notify(@row, packet)
    assert_response :success
    assert_equal "active", check["state"]
    assert_equal 1, @queries
  end

  test "the configured version two fee uses its original payment and the regular verified receiver" do
    fee(checkout: false)
    prepare_channel(MembershipFees::Checkout, "v2")
    stub_wechat("v2", :post, "/pay/orderquery") do |request|
      @queries += 1
      assert_equal @row.payment_no, request.fetch("out_trade_no")
      data(@row)
    end
    assert_equal "active", check["state"]
    assert_read_only { assert_equal "active", check["state"] }
    assert_equal 1, @queries
  end

  %w[payer total number].each do |field|
    test "the verified receipt must match the original #{field}" do
      sale
      packet = data(@row)
      case field
      when "payer" then packet["payer"]["openid"] = "another"
      when "total" then packet["amount"]["total"] += 100
      when "number" then packet["out_trade_no"] = Payments.generate_number
      end
      channel { packet }
      check(status: :conflict)
      assert_equal "reserved", @row.reload.state
      assert_equal 1, @plan.allocations.count
      assert_nil @row.pass_card
      assert_read_only { assert_equal "reconcile", check["state"] } unless field == "number"
      assert_equal 1, @queries
    end
  end

  test "a fee that changed price while paying is reconciled without giving a level" do
    fee
    publish(5700)
    channel { data(@row) }
    assert_equal "reconcile", check["state"]
    assert_equal "reconcile", @row.reload.state
    assert_nil @row.fee["applied_at"]
    assert_read_only { assert_equal "reconcile", check["state"] }
    assert_equal 1, @queries
  end

  test "a sale is only reserved before checkout and covered settlement does not open a cashier" do
    sale(checkout: false)
    assert_read_only { assert_equal "reserved", check["state"] }
    assert_nil @row.reload.payment_no
    assert_nil @row.pass_card
  end

  test "a zero cash pass already covered is read back without contacting the channel" do
    sale(covered: true)
    assert_read_only { assert_equal "paid", check["state"] }
    assert_equal 0, @row.payable
    assert_nil @row.payment_no
    assert_equal 1, PassCard.where(pass_purchase: @row).count
  end

  test "an original sale is issued exactly once and a later callback cannot reissue it" do
    sale
    packet = data(@row)
    channel { packet }
    assert_equal "paid", check["state"]
    assert_read_only { assert_equal "paid", check["state"] }
    notify(@row, packet)
    assert_response :success
    assert_equal 1, @queries
    assert_equal 1, PassCard.where(pass_purchase: @row).count
    assert_equal 1, @row.marketing_events.where(action: "settle").count
  end

  test "a disputed sale has one reservation, no card, and keeps its original evidence after CLOSED" do
    grant_points(1700)
    sale(points: true)
    assert_equal 15300, @row.payable
    packet = data(@row)
    packet["amount"]["payer_total"] = 15200
    channel { packet }
    assert_equal "reconcile", check["state"]
    evidence = @row.reload.payment.deep_dup
    assert_equal [ "cash", @transaction, 15200 ], evidence.values_at("issue", "transaction_no", "paid_cents")
    channel { data(@row, state: "CLOSED") }
    assert_read_only { assert_equal "reconcile", check["state"] }
    assert_equal 1, @queries
    assert_raises(Payments::InvalidResult) { Payments.new.query(@row.payment_no) }
    assert_equal 2, @queries
    assert_equal evidence, @row.reload.payment
    assert_nil @row.pass_card
    assert_equal 1, @plan.allocations.count
    assert_equal 1700, Points::Book.read(@buyer).held
    assert_equal "held", @coupon.reload.state
    refute @row.marketing_events.exists?(action: "settle")
  end

  test "unconfirmed status retains inventory and only confirmed closure can release once" do
    sale
    channel { data(@row, state: "USERPAYING") }
    assert_equal [ "reserved", false ], check.values_at("state", "retry_allowed")
    assert_equal 1, @plan.allocations.count
    channel { data(@row, state: "CLOSED") }
    assert_equal [ "closed", false ], check.values_at("state", "retry_allowed")
    assert_read_only { assert_equal "closed", check["state"] }
    assert_equal 2, @queries
    assert_equal 0, @plan.allocations.count
    assert_nil @row.reload.pass_card
  end

  test "an ambiguous receipt stays unresolved without an extra channel call after evidence is recorded" do
    fee
    result = data(@row)
    result["amount"]["payer_total"] -= 100
    channel { result }
    assert_equal "reconcile", check["state"]
    assert_equal "paying", @row.reload.state
    assert_equal "cash", @row.payment["issue"]
    assert_read_only { assert_equal "reconcile", check["state"] }
    assert_equal 1, @queries
  end

  test "buyer identity, application and role are checked again even on local only reads" do
    fee
    channel { data(@row) }
    check(status: :unauthorized, token: nil)
    check(status: :not_found, token: issue(UserApp.for_app(@mini_program).find_by!(user: @other)))
    alternate = @apps.last
    check(status: :not_found, app: alternate, token: issue(UserApp.for_app(alternate).find_by!(user: @buyer)))
    check(status: :not_found, body: { number: "000000000001" })
    Taker.create!(area: @area, user: @buyer, name: "叶杉", nickname: "小叶", status: 4, phone: "13000001234")
    get route("session/role"), headers: auth(@token)
    assert_response :ok
    before = response.parsed_body["role_version"]
    staff = switch("staff", before)
    check(status: :conflict, role: staff)
    check(status: :conflict)
    current = switch("user", staff)
    check(status: :conflict, role: before)
    assert_equal 0, @queries
    assert_equal "active", check(role: current)["state"]
    assert_equal 1, @queries
  end

  test "payment identity, configuration version and original reserve amount cannot be overridden" do
    sale
    channel { data(@row) }
    original = @row.payment
    %w[identity_id app_id appid payer_id].each do |field|
      @row.update!(payment: original.merge(field => "different"))
      check(status: :not_found)
    end
    [ { "config_ref" => "bad" }, { "version" => "v1" }, { "channel" => "other" },
      { "prepay_outcome" => "unknown_field" }, { "prepay_attempt" => nil } ].each do |field|
      @row.update!(payment: original.merge(field))
      check(status: :conflict)
    end
    @row.update!(payment: original)
    PassPurchase.where(id: @row.id).update_all(snapshot: @row.snapshot.merge("due" => 100))
    check(status: :conflict)
    assert_equal 0, @queries
  end

  test "a role revoked during the request cannot read the accepted receipt" do
    fee
    channel do
      MiniProgramSession.new(@mini_program, @token).revoke!
      data(@row)
    end
    check(status: :unauthorized)
    assert_equal "active", @row.reload.state
    assert_equal 1, @queries
    assert_equal "active", check(token: issue(@identity.reload))["state"]
    assert_equal 1, @queries
  end

  test "a concurrent checkout does not permit another request, while unsettled failures remain unknown" do
    fee
    channel { data(@row, state: "NOTPAY") }
    Payments::OrderLock.try_synchronize(:checkout, @row.payment_no) do
      check(status: :conflict)
      true
    end
    assert_equal 0, @queries
    assert_equal [ "paying", true ], check.values_at("state", "retry_allowed")
    assert_equal 1, @queries
    channel { raise Payments::Unavailable }
    check(status: :conflict)
    assert_equal "paying", @row.reload.state
    assert_nil @row.paid
  end

  test "strict body only, demo blocks queries, no aliases for checkout or settlement" do
    old = ENV["STARTER_DEMO_MODE"]
    sale
    channel { data(@row) }
    check(status: :bad_request, body: {})
    check(status: :bad_request, body: '{"number":"a","number":"b"}')
    check(status: :bad_request, suffix: "?attempt=2")
    %i[payment_no paid appid version signature outcome user_id].each do |field|
      check(status: :bad_request, body: { number: @row.number, field => "invalid" })
    end
    ENV["STARTER_DEMO_MODE"] = "1"
    check(status: :unprocessable_content)
    assert_equal 0, @queries
    assert_equal "reserved", @row.reload.state
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  private

  def publish(price)
    level = { "code" => "silver", "name" => "银卡", "enabled" => true, "rank" => 1,
      "auto" => true, "count" => 1, "amount" => 5000, "plan" => "plan-silver", "price" => price }
    Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version,
      basis: Memberships.policy.default_basis, mode: "difference", levels: [ level ], reason: "调整")
  end

  def fee(checkout: true)
    publish(3900)
    quote = MembershipFees::Purchase.quote(@a, "silver")
    @row = MembershipFees::Purchase.confirm!(@a, ticket: quote["ticket"])
    prepare_channel(MembershipFees::Checkout) if checkout
  end

  def sale(points: false, covered: false, checkout: true)
    group = { title: "门诊", items: [ @service.code ], units: 3,
      names: { @service.code => @service.name }, durations: { @service.code => @service.duration } }
    @plan = MarketingOffer.create!(name: "安心门诊卡", kind: "plan", enabled: true, stock: 1,
      terms: { groups: { office: group }, price: 18000, activation: "first", gift: true, days: 90, activate_days: 30, redeem: true })
    if covered || points
      @coupon = Coupon.create!(user: @buyer, app: @mini_program, state: "available", source: "claim",
        marketing_offer: MarketingOffer.create!(name: "购卡礼遇", kind: "coupon", enabled: true, terms: {}),
        starts_at: 1.day.ago, expires_at: 2.days.from_now,
        snapshot: { name: "购卡礼遇", scope: "plans", plans: [ @plan.id ], minimum: 0, discount: covered ? 18000 : 1000, points: true })
    end
    options = { offer: @plan, user: @buyer, use_points: points, coupon: @coupon }
    @row = Marketing::Passes.reserve!(**options, app: @mini_program, number: "sale-0203", version: @plan.lock_version,
      expected: Marketing::Passes.price(**options), deadline: 30.minutes.from_now)
    if covered
      Marketing::Passes.settle!(purchase: @row, outcome: "paid", cents: 0, paid_at: Time.current)
      @row.reload
    elsif checkout
      prepare_channel(PassSales::Checkout)
    end
  end

  def prepare_channel(service, version = "v3")
    generate_payment_keys
    configure(version)
    stub_wechat(version, :post, version == "v2" ? "/pay/unifiedorder" : "/v3/pay/transactions/jsapi") do
      { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay" }
    end
    service.new(@a, http: HttpConnection).checkout!(@row.id, client_ip: "127.0.0.1")
    @row.reload
    travel 2.seconds
  end

  def channel(&reply)
    stub_query(@row) do
      @queries += 1
      reply.call
    end
  end

  def assert_read_only(&block) = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i, &block)
  def issue(identity) = MiniProgramSession.issue!(identity).fetch(:token)
  def auth(token) = token ? { "Authorization" => "Bearer #{token}" } : {}
  def route(action, app = @mini_program) = "/api/apps/wechat/#{app.appid}/#{action}"
  def resource = @row.is_a?(MembershipRecord) ? "membership_purchases" : "pass_purchases"

  def switch(target, role)
    post route("session/role/#{target}"), params: { role_version: role }, as: :json, headers: auth(@token)
    assert_response :ok
    response.parsed_body["role_version"]
  end

  def check(status: :ok, token: @token, app: @mini_program, role: nil, body: { number: @row.number }, suffix: "")
    headers = auth(token).merge("Content-Type" => "application/json")
    headers["X-Role-Version"] = role if role
    url = route("#{resource}/#{@row.id}/payment/query#{suffix}", app)
    post url, params: body.is_a?(String) ? body : body.to_json, headers: headers
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_not_includes response.body, @row.payment_no if @row.payment_no
    refute_match(/transaction_no|token|config_ref|openid|mch_id|payer_id|payment_no|identity_id|holder_id|pass_card_id|paid_cents/, response.body)
    return unless status == :ok
    result = response.parsed_body
    assert_equal %w[due id number retry_allowed state], result.keys.sort
    assert_includes [ true, false ], result["retry_allowed"]
    assert_equal [ @row.id, @row.number, @row.payable ], result.values_at("id", "number", "due")
    result
  end
end
