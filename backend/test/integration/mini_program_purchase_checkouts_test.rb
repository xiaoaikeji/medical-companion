require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramPurchaseCheckoutsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService

  setup do
    @auth = login(@identity)
    @admin = create_authorized_admin!(username: "purchase_cashier", role: "super_admin")
    @attempts = 0
  end

  test "fee remains pending until the original query and reuses the same payment" do
    channel
    publish
    proof = fee_quote
    assert_equal 3900, proof.dig("offer", "due")
    receipt = submit("membership_purchases", proof.slice("confirmation"))
    assert_equal "created", receipt["state"]
    @row = MembershipRecord.fees.sole
    verify_cashier("paying", "RSA")
    assert_equal "basic", Memberships::Account.read(@buyer).current["level"]
    settle("active")
    assert_equal "silver", Memberships::Account.read(@buyer).current["level"]
  end

  test "a cross-app coupon, points and the last unit stay held until the verified payment" do
    channel("v2")
    input = selection
    request = confirmation(input)
    assert_no_reservation
    receipt = submit(purchase_path, request)
    assert_equal receipt, submit(purchase_path, request)
    assert_equal %w[due expires_at id number state], receipt.keys.sort
    assert_match BusinessNumber::FORMAT, receipt["number"]
    assert_equal 15_300, receipt["due"]
    @row = PassPurchase.sole
    assert_equal @row.id, receipt["id"]
    assert_equal "reserved", receipt["state"]
    assert_equal "held", @coupon.reload.state
    assert_equal 1700, @row.snapshot["points"]
    assert_nil @row.payment_no
    assert_empty PassCard.all
    assert_equal 1, MarketingEvent.where(action: "purchase").count
    submit(purchase_path, request.merge(use_points: false), status: :conflict)
    verify_cashier("reserved", "HMAC-SHA256")
    submit(purchase_path, request, status: :conflict)
    assert_empty PassCard.all
    settle("paid")
    assert_equal "used", @coupon.reload.state
    assert_equal @buyer, PassCard.sole.holder
  end

  test "without payment material or a local adapter no new positive order or reservation can be made" do
    publish
    proof = fee_quote
    request = confirmation(selection)
    assert_channel_closed(proof, request)
    @stubs.get("/v3/example") { flunk "不得访问渠道" }
    assert_channel_closed(proof, request)
    channel
    previous = Faraday.default_adapter
    begin
      Faraday.default_adapter = :net_http
      assert_channel_closed(proof, request)
    ensure
      Faraday.default_adapter = previous
    end
    submit("membership_purchases", proof.slice("confirmation"))
    submit(purchase_path, request)
    begin
      Faraday.default_adapter = :net_http
      [ MembershipRecord.fees.sole, PassPurchase.sole ].each do |row|
        @row = row
        no_writes do
          cashier(status: :conflict)
          assert_equal row.state, cashier("query")["state"]
        end
        assert_nil row.reload.payment_no
      end
    ensure
      Faraday.default_adapter = previous
    end
    assert_equal 0, @attempts
  end

  test "the same preview does not survive a changed price, identity, account, login or UTC confirmation window" do
    channel
    input = selection
    request = confirmation(input)
    no_writes do
      submit(purchase_path, request.merge(key: "other"), status: :conflict)
      submit(purchase_path, request.merge(confirmation: "a" * 64), status: :conflict)
      submit(purchase_path, request.merge(confirmed: false), status: :bad_request)
      submit(purchase_path, request, headers: @auth.except("X-Role-Version"), status: :conflict)
      submit(purchase_path, request, headers: {}, status: :unauthorized)
      submit(purchase_path, request, app: @apps.last, status: :unauthorized)
      submit(purchase_path, request.merge(due: 1), status: :bad_request)
      submit("#{purchase_path}/preview", input.merge(use_points: 1), status: :bad_request)
    end
    other = login(UserApp.for_app(@mini_program).find_by!(user: @other))
    submit(purchase_path, request, headers: other, status: :conflict)
    submit(purchase_path, request, headers: login(@identity), status: :conflict)
    travel 16.minutes do
      submit(purchase_path, request, status: :conflict)
    end
    @plan.update!(terms: @plan.terms.merge("price" => 22_000))
    submit(purchase_path, request, status: :conflict)
    submit(purchase_path, request.merge(version: @plan.lock_version), status: :conflict)
    assert_no_reservation
  end

  test "switching out of and back into buyer role invalidates both offers and the old cashier header" do
    channel
    publish
    Taker.create!(user: @buyer, area: @area, name: "吴欣", nickname: "欣欣", phone: "00000", status: 4)
    @auth = login(@identity)
    proof = fee_quote.slice("confirmation")
    input = selection
    request = confirmation(input)
    staff = switch(@auth, "staff")
    submit("membership_purchases", proof, headers: staff, status: :conflict)
    submit("membership_purchases/quote", { target: "silver" }, headers: staff, status: :conflict)
    submit(purchase_path, request, headers: staff, status: :conflict)
    current = switch(staff, "user")
    [ @auth, current, current.except("X-Role-Version") ].each do |headers|
      submit("membership_purchases", proof, headers: headers, status: :conflict)
      submit(purchase_path, request, headers: headers, status: :conflict)
    end
    assert_empty MembershipRecord.fees
    assert_no_reservation
    @auth = current
    submit(purchase_path, confirmation(input))
    @row = PassPurchase.sole
    staff = switch(@auth, "staff")
    cashier(status: :conflict, headers: staff)
    @auth = switch(staff, "user")
    cashier(status: :conflict, headers: current)
    assert_nil @row.reload.payment_no
    assert_equal 0, @attempts
  end

  test "only original owners, identifiers and applications can start a cashier" do
    channel
    publish
    submit("membership_purchases", fee_quote.slice("confirmation"))
    request = confirmation(selection)
    submit(purchase_path, request)
    other = login(UserApp.for_app(@mini_program).find_by!(user: @other))
    foreign = login(UserApp.for_app(@apps.last).find_by!(user: @buyer))
    [ MembershipRecord.fees.sole, PassPurchase.sole ].each do |row|
      @row = row
      no_writes do
        cashier(headers: {}, status: :unauthorized)
        cashier(headers: @auth.except("X-Role-Version"), status: :conflict)
        cashier(headers: other, status: :not_found)
        cashier(headers: foreign, app: @apps.last, status: :not_found)
        cashier(body: { number: "000000000000" }, status: :not_found)
        cashier(body: { number: row.number, due: 1 }, status: :bad_request)
        cashier(body: '{"number":"000000000000","number":"000000000000"}', status: :bad_request)
        cashier("checkout?number=1", status: :bad_request)
        travel 1.hour do
          cashier(status: :conflict)
        end
      end
      assert_nil row.reload.payment_no
    end
    assert_equal 0, @attempts
  end

  test "zero purchases keep the separate explicit cover flow and cannot trigger a prepayment" do
    input = selection(discount: 18_000)
    submit("#{purchase_path}/preview", input, status: :conflict)
    assert_no_reservation
    cover = purchase_path.delete_suffix("purchase") + "cover"
    proof = submit("#{cover}/preview", input)
    submit(cover, input.merge(confirmation: proof.fetch("confirmation"), confirmed: true))
    @row = PassPurchase.sole
    assert_equal 0, @row.payable
    assert_equal "paid", @row.state
    channel
    no_writes { cashier(status: :conflict) }
    assert_nil @row.reload.payment_no
    assert_equal 0, @attempts
  end

  test "an ambiguous attempt is not repeated and keeps the original hold until reconciliation" do
    channel { raise Payments::Unavailable }
    request = confirmation(selection)
    submit(purchase_path, request)
    @row = PassPurchase.sole
    cashier(status: :conflict)
    assert_equal "unknown", @row.reload.payment["prepay_outcome"]
    assert_equal 1, @attempts
    no_writes { cashier(status: :conflict) }
    assert_equal "held", @coupon.reload.state
    assert_equal 1, Points::Book.read(@buyer).holds.size
    assert_empty PassCard.all
    settle("paid")
  end

  test "a session revoked during the channel call must not receive a cashier" do
    channel { MiniProgramSession.new(@mini_program, @auth.fetch("Authorization").delete_prefix("Bearer ")).revoke! }
    publish
    submit("membership_purchases", fee_quote.slice("confirmation"))
    @row = MembershipRecord.fees.sole
    cashier(status: :unauthorized)
    assert_equal 1, @attempts
    assert_nil @row.reload.paid
    assert_nil @row.payment["prepay_id"]
    @auth = login(@identity.reload)
    no_writes { cashier(status: :conflict) }
    assert_equal 1, @attempts
  end

  test "the catalogue, coupon, points ledger and immutable result agree or the purchase rolls back" do
    channel
    input = selection
    request = confirmation(input)
    failure = ->(entry) { raise Marketing::Error if entry.action == "purchase" }
    MarketingEvent.set_callback(:create, :before, failure)
    begin
      submit(purchase_path, request, status: :conflict)
    ensure
      MarketingEvent.skip_callback(:create, :before, failure)
    end
    assert_no_reservation
    @area.update!(enabled: false)
    submit(purchase_path, request, status: :unprocessable_content)
    @area.update!(enabled: true)
    Points::Ledger.new(@buyer).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex,
      app: @mini_program, amount: 1, remark: "履约赠分")
    submit(purchase_path, request, status: :conflict)
    assert_no_reservation
    submit(purchase_path, confirmation(input))
    @row = PassPurchase.sole
    # Simulate inconsistent historical data on this isolated row only.
    PassPurchase.where(id: @row.id).update_all(snapshot: @row.snapshot.merge("due" => @row.payable - 1))
    no_writes { cashier(status: :conflict) }
    assert_nil @row.reload.payment_no
    assert_equal 0, @attempts
  end

  test "a positive reservation without points or coupons keeps the original price and never issues a card early" do
    channel
    input = selection.except(:coupon_id).merge(use_points: false)
    request = confirmation(input)
    submit(purchase_path, request)
    @row = PassPurchase.sole
    assert_equal 18_000, @row.payable
    assert_equal "available", @coupon.reload.state
    assert_empty Points::Book.read(@buyer).holds
    @plan.update!(terms: @plan.terms.merge("price" => 21_000))
    verify_cashier("reserved", "RSA")
    assert_empty PassCard.all
    settle("paid")
    assert_equal 1, PassCard.count
  end

  test "configured merchant collects the fee once through the production transport" do
    channel
    publish
    production_channel do
      assert_same HttpConnection, PurchasePaymentChannel.transport!
      assert_raises(Payments::Unavailable) { MembershipFees::Checkout.new(nil, http: Object.new) }
      original("fee")
      verify_cashier("paying", "RSA")
      settle("active")
      assert_equal 1, MembershipEvent.where(action: "settle").count
    end
  end

  test "configured merchant collects the pass once through the production transport" do
    channel("v2")
    production_channel do
      assert_same HttpConnection, PurchasePaymentChannel.transport!
      assert_raises(Payments::Unavailable) { PassSales::Checkout.new(nil, http: Object.new) }
      original("pass")
      verify_cashier("reserved", "HMAC-SHA256")
      settle("paid")
      assert_equal @buyer, PassCard.sole.holder
    end
  end

  test "an inactive buyer cannot receive a free upgrade during late fee reconciliation" do
    channel
    publish
    original("fee")
    cashier
    @buyer.update!(status: "disabled")
    travel 2.seconds
    original = MembershipFees::Account.instance_method(:promote!)
    begin
      MembershipFees::Account.define_method(:promote!) { |_| raise "原账号失效后禁止触发自动升级" }
      notify(@row.reload, data(@row))
      assert_response :success
      assert_equal "reconcile", @row.reload.state
      assert_equal @row.payable, @row.paid
    ensure
      MembershipFees::Account.define_method(:promote!, original)
    end
  end

  test "production with no merchant or no receiver never occupies the last unit" do
    publish
    proof = fee_quote
    request = confirmation(selection)
    production_channel { assert_channel_closed(proof, request) }
    channel
    prior = Rails.application.config.x.payments.receiver
    begin
      Rails.application.config.x.payments.receiver = nil
      production_channel { assert_channel_closed(proof, request) }
    ensure
      Rails.application.config.x.payments.receiver = prior
    end
    assert_equal 0, @attempts
  end

  test "expiration closes only proven unsubmitted purchases and releases each hold once" do
    channel
    publish
    original("fee")
    original("pass")
    assert_empty PurchasePaymentSweep.run
    assert_equal "held", @coupon.reload.state
    travel 25.minutes
    AppointmentPaymentWorker.new.perform
    assert_equal "closed", MembershipRecord.fees.sole.state
    assert_equal "closed", @row.reload.state
    assert_equal "available", @coupon.reload.state
    assert_empty Points::Book.read(@buyer).holds
    assert_empty PassCard.all
    assert_equal 0, @attempts
    no_writes { assert_empty PurchasePaymentSweep.run }
  end

  %w[fee pass].each do |kind|
    test "#{kind} collects only the original account's charge even after deactivation" do
      channel
      publish
      original(kind)
      cashier
      travel 2.seconds
      packet = data(@row.reload)
      @buyer.update!(status: "disabled")
      cashier(status: :forbidden)
      stub_query(@row) { packet }
      assert_empty PurchasePaymentSweep.run
      assert_original_receipt(kind, packet)
      assert_equal "disabled", @buyer.reload.status
    end

    test "#{kind} cannot follow an identity onto a new account" do
      channel
      publish
      original(kind)
      cashier
      travel 2.seconds
      packet = data(@row.reload)
      # Simulate the binding moving after payment. No login history or
      # purchase history is copied to the successor.
      successor = User.create!(platform: @buyer.platform)
      UserApp.where(id: @identity.id).update_all(user_id: successor.id, sessions: {}, role_sessions: {})
      @auth = login(@identity.reload)
      cashier(status: :not_found)
      cashier("query", status: :not_found)
      stub_query(@row) { packet }
      assert_empty PurchasePaymentSweep.run
      assert_original_receipt(kind, packet)
      assert_empty PassCard.where(holder: successor)
      assert_empty MembershipRecord.where(user: successor)
      assert_empty PointOperation.where(user: successor)
      cashier("query", status: :not_found)
    end

    test "#{kind} does not return a cashier if its buyer switches to staff while prepaying" do
      Taker.create!(user: @buyer, area: @area, name: "吴欣", nickname: "欣欣", phone: "00000", status: 4)
      @auth = login(@identity)
      channel do
        token = @auth.fetch("Authorization").delete_prefix("Bearer ")
        @identity.reload.with_lock do
          MiniProgramRole.new(@identity, token, lock: true).switch!("staff", @auth.fetch("X-Role-Version"))
        end
      end
      publish
      original(kind)
      cashier(status: :conflict)
      refute_includes response.body, "payment_params"
      assert_equal 1, @attempts
      assert_nil @row.reload.payment["prepay_id"]
      assert_unsettled(kind)
      travel 2.seconds
      packet = data(@row)
      stub_query(@row) { packet }
      assert_empty PurchasePaymentSweep.run
      assert_equal(kind == "fee" ? "active" : "paid", @row.reload.state)
      assert_equal @row.payable, @row.paid
    end

    test "#{kind} with a number but no committed attempt can expire without a channel request" do
      channel
      publish
      original(kind)
      previous = Payments.instance_method(:checkout)
      begin
        Payments.define_method(:checkout) { |*, **| raise Payments::Unavailable }
        cashier(status: :conflict)
      ensure
        Payments.define_method(:checkout, previous)
      end
      assert_predicate @row.reload.payment_no, :present?
      assert_equal false, @row.payment["prepay_attempted"]
      assert_empty PurchasePaymentSweep.run
      assert_unsettled(kind)
      travel 25.minutes
      assert_empty PurchasePaymentSweep.run
      assert_equal "closed", @row.reload.state
      assert_equal 0, @attempts
      assert_empty Points::Book.read(@buyer).holds
      assert_equal "available", @coupon.reload.state if kind == "pass"
    end

    test "#{kind} settles after local ledger failure only once with the same receipt" do
      channel
      publish
      original(kind)
      cashier
      travel 2.seconds
      packet = data(@row.reload)
      model = kind == "fee" ? MembershipEvent : MarketingEvent
      fail_commit = ->(record) { raise Payments::DeliveryError if record.action == "settle" }
      model.set_callback(:create, :before, fail_commit)
      begin
        notify(@row, packet)
        assert_response :service_unavailable
        assert_unsettled(kind)
        assert_nil @row.payment["transaction_no"]
      ensure
        model.skip_callback(:create, :before, fail_commit)
      end
      notify(@row, packet)
      assert_response :success
      assert_equal @row.reload.payable, @row.paid
      assert_equal @buyer, @row.user
    end

    test "#{kind} remains payable on the original account after a normal logout" do
      channel
      publish
      original(kind)
      cashier
      travel 2.seconds
      packet = data(@row.reload)
      MiniProgramSession.new(@mini_program, @auth.fetch("Authorization").delete_prefix("Bearer ")).revoke!
      cashier("query", status: :unauthorized)
      stub_query(@row) { packet }
      assert_empty PurchasePaymentSweep.run
      assert_equal(kind == "fee" ? "active" : "paid", @row.reload.state)
      assert_equal @row.payable, @row.paid
      assert_equal @buyer, @row.user
    end

    test "#{kind} keeps the first disputed payment if a later success revises the payment time" do
      channel
      publish
      original(kind)
      cashier
      travel 25.minutes
      packet = data(@row.reload)
      notify(@row, packet)
      assert_response :success
      original = @row.reload.payment.deep_dup
      assert_equal "time", original["issue"]
      notify(@row, packet)
      assert_response :success
      notify(@row, data(@row, time: (@row.created_at + 2.seconds).floor))
      assert_response :bad_request
      stub_query(@row) { data(@row, state: "CLOSED") }
      assert_raises(Payments::InvalidResult) { Payments.new.query(@row.payment_no) }
      assert_empty PurchasePaymentSweep.run
      assert_equal original, @row.reload.payment
      assert_nil @row.paid
      assert_unsettled(kind)
    end

    test "#{kind} confirms an on-time charge after expiry even if the buyer has switched to staff" do
      channel
      publish
      Taker.create!(user: @buyer, area: @area, name: "吴欣", nickname: "欣欣", phone: "00000", status: 4)
      @auth = login(@identity)
      original(kind)
      cashier
      @auth = switch(@auth, "staff")
      cashier(status: :conflict)
      travel 2.seconds
      packet = data(@row.reload)
      stub_query(@row) { packet }
      travel 25.minutes
      assert_empty PurchasePaymentSweep.run
      assert_equal(kind == "fee" ? "active" : "paid", @row.reload.state)
      assert_equal @row.payable, @row.paid
      assert_equal @buyer, @row.user
      notify(@row, packet)
      assert_response :success
      assert_empty PurchasePaymentSweep.run
      assert_equal 1, @attempts
    end

    test "#{kind} does not release unresolved attempts and requires a close confirmation" do
      channel { raise Payments::Unavailable }
      publish
      original(kind)
      cashier(status: :conflict)
      assert_equal "unknown", @row.reload.payment["prepay_outcome"]
      state = "USERPAYING"
      calls = []
      stub_query(@row) { calls << state; data(@row, state: state) }
      stub_close(@row) { calls << "close"; state = "CLOSED"; nil }
      travel 25.minutes
      assert_empty PurchasePaymentSweep.run
      assert_equal [ "USERPAYING" ], calls
      assert_unsettled(kind)
      state = "NOTPAY"
      assert_empty PurchasePaymentSweep.run
      assert_equal %w[USERPAYING NOTPAY close CLOSED], calls
      assert_equal "closed", @row.reload.state
      assert_equal "available", @coupon.reload.state if kind == "pass"
      assert_empty Points::Book.read(@buyer).holds
      assert_empty PurchasePaymentSweep.run
      assert_equal 4, calls.length
    end

    test "#{kind} lacks authority to release an attempt with missing dispatch evidence" do
      channel
      publish
      original(kind)
      cashier
      @row.reload.update!(payment: @row.payment.except("prepay_attempted"))
      travel 25.minutes
      assert_raises(Payments::InvalidResult) { PurchasePaymentSweep.new(@row).check! }
      assert_unsettled(kind)
    end
  end

  private

  def original(kind)
    if kind == "fee"
      submit("membership_purchases", fee_quote.slice("confirmation"))
      @row = MembershipRecord.fees.sole
    else
      input = selection
      submit(purchase_path, confirmation(input))
      @row = PassPurchase.sole
    end
  end

  def assert_original_receipt(kind, packet)
    assert_equal @buyer, @row.reload.user
    if kind == "fee"
      assert_equal @row.payable, @row.paid
      assert_equal true, @row.payment["verified"]
      assert_equal "reconcile", @row.state
      assert_equal "basic", Memberships::Account.read(@buyer).current["level"]
    else
      payment = @row.payment.deep_dup
      assert_equal [ @transaction, @row.payable, "state" ], payment.values_at("transaction_no", "paid_cents", "issue")
      assert_empty PurchasePaymentSweep.run
      assert_unsettled(kind)
      assert_equal payment, @row.reload.payment
    end
    notify(@row, packet)
    assert_response :success
    assert_equal 1, @attempts
  end

  def assert_unsettled(kind)
    assert_nil @row.reload.paid
    if kind == "fee"
      assert_equal "paying", @row.state
      assert_equal "basic", Memberships::Account.read(@buyer).current["level"]
    else
      assert_equal "reserved", @row.state
      assert_equal "held", @coupon.reload.state
      assert_equal 1, Points::Book.read(@buyer).holds.size
      assert_empty PassCard.all
    end
  end

  # Keep the actual HTTP builder and signed local WeChat fixtures. Only the
  # environment selector changes, and external sockets are never required.
  def production_channel
    assert_operator Faraday.default_adapter, :<=, Faraday::Adapter::Test
    saved = Rails.method(:env)
    production = ActiveSupport::EnvironmentInquirer.new("production")
    Rails.define_singleton_method(:env) { production }
    yield
  ensure
    Rails.define_singleton_method(:env, saved) if saved
  end

  def publish
    level = { "code" => "silver", "name" => "银卡", "enabled" => true, "rank" => 1,
      "auto" => true, "count" => 1, "amount" => 5000, "plan" => "plan-silver", "price" => 3900 }
    Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version,
      basis: Memberships.policy.default_basis, mode: "difference", levels: [ level ], reason: "调整")
  end

  def selection(discount: 1000)
    group = { title: "门诊", items: [ @service.code ], units: 3,
      names: { @service.code => @service.name }, durations: { @service.code => @service.duration } }
    @plan = MarketingOffer.create!(name: "安心门诊卡", kind: "plan", enabled: true, stock: 1,
      terms: { groups: { office: group }, price: 18000, activation: "first", gift: true, days: 90, activate_days: 30, redeem: true })
    @coupon = Coupon.create!(user: @buyer, app: @apps.last, state: "available", source: "claim",
      marketing_offer: MarketingOffer.create!(name: "购卡礼遇", kind: "coupon", enabled: true, terms: {}),
      starts_at: 1.day.ago, expires_at: 2.days.from_now,
      snapshot: { name: "购卡礼遇", scope: "plans", plans: [ @plan.id ], minimum: 0, discount: discount, points: true })
    Points::Ledger.new(@buyer).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex,
      app: @mini_program, amount: 3200, remark: "履约赠分")
    { area_id: @area.id, version: @plan.lock_version, coupon_id: @coupon.id, use_points: true, key: "spring-purchase" }
  end

  def channel(version = "v3", &block)
    generate_payment_keys
    configure(version)
    stub_wechat(version, :post, version == "v2" ? "/pay/unifiedorder" : "/v3/pay/transactions/jsapi") do |params|
      @attempts += 1
      @row.reload
      assert_equal @row.payment_no, params.fetch("out_trade_no")
      assert_equal "in_flight", @row.payment["prepay_outcome"]
      assert_equal @row.payable, version == "v2" ? params.fetch("total_fee").to_i : params.dig("amount", "total")
      block&.call
      { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay" }
    end
  end

  def verify_cashier(state, type)
    first = cashier
    assert_equal %w[due expires_at id number payment_params state], first.keys.sort
    assert_equal [ @row.id, @row.number, state, @row.payable ], first.values_at("id", "number", "state", "due")
    assert_equal type, first.dig("payment_params", "signType")
    assert_equal %w[nonceStr package paySign signType timeStamp], first.fetch("payment_params").keys.sort
    assert Time.iso8601(first["expires_at"]).future?
    assert_match(/\.\d{3}Z\z/, first["expires_at"])
    assert_nil @row.reload.paid
    payment_no = @row.payment_no
    assert_equal first.dig("payment_params", "package"), cashier.dig("payment_params", "package")
    assert_equal 1, @attempts
    assert_equal payment_no, @row.reload.payment_no
  end

  def settle(state)
    travel 2.seconds
    packet = data(@row)
    if @row.payment["version"] == "v2"
      stub_wechat("v2", :post, "/pay/orderquery") { packet }
    else
      stub_query(@row) { packet }
    end
    assert_equal state, cashier("query")["state"]
    assert_equal state, cashier("query")["state"]
    notify(@row, packet)
    assert_response :success
    no_writes { cashier(status: :conflict) }
    assert_equal 1, @attempts
  end

  def login(identity)
    identity.update!(last_sign_in_at: Time.current) unless identity.last_sign_in_at
    token = MiniProgramSession.issue!(identity).fetch(:token)
    version = MiniProgramRole.new(identity.reload, token).state.fetch(:role_version)
    { "Authorization" => "Bearer #{token}", "X-Role-Version" => version }
  end

  def switch(headers, role)
    post route("session/role/#{role}"), params: { role_version: headers.fetch("X-Role-Version") }, headers: headers, as: :json
    assert_response :ok
    headers.merge("X-Role-Version" => response.parsed_body.fetch("role_version"))
  end

  def assert_channel_closed(proof, request)
    no_writes do
      submit("membership_purchases", proof.slice("confirmation"), status: :conflict)
      assert_equal "purchase_payment_unavailable", response.parsed_body["code"]
      submit(purchase_path, request, status: :conflict)
      assert_equal "purchase_payment_unavailable", response.parsed_body["code"]
    end
    assert_empty MembershipRecord.fees
    assert_no_reservation
  end

  def assert_no_reservation
    assert_empty PassPurchase.all
    assert_empty PassCard.all
    assert_empty MarketingEvent.where(kind: "plan", action: %w[reserve purchase])
    assert_equal "available", @coupon.reload.state
    assert_empty Points::Book.read(@buyer).holds
  end

  def no_writes(&block) = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i, &block)
  def fee_quote = submit("membership_purchases/quote", { target: "silver" })
  def purchase_path = "pass_offers/#{@plan.id}/purchase"
  def route(action, app = @mini_program) = "/api/apps/wechat/#{app.appid}/#{action}"

  def confirmation(input)
    proof = submit("#{purchase_path}/preview", input)
    assert_equal %w[area_id confirmation coupon_id discount_cents due_cents offer offset_cents points], proof.keys.sort
    assert_match(/\A[0-9a-f]{64}\z/, proof.fetch("confirmation"))
    input.merge(confirmed: true, confirmation: proof.fetch("confirmation"))
  end

  def cashier(action = "checkout", body: { number: @row.number }, **options)
    resource = @row.is_a?(MembershipRecord) ? "membership_purchases" : "pass_purchases"
    submit("#{resource}/#{@row.id}/payment/#{action}", body, **options)
  end

  def submit(path, body, headers: @auth, app: @mini_program, status: :ok)
    post route(path, app), params: body.is_a?(String) ? body : body.to_json, headers: headers.merge("Content-Type" => "application/json")
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/transaction_no|config_ref|openid|mch_id|payer_id|payment_no|identity_id|holder_id|pass_card_id/, response.body)
    refute_includes response.body, "paid_cents" unless path.end_with?("/cover")
    response.parsed_body if status == :ok
  end
end
