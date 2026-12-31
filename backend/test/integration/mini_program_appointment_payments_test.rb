require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class MiniProgramAppointmentPaymentsTest < ActionDispatch::IntegrationTest
  include AppointmentService

  setup do
    @values[:service_version] = @service.lock_version
    @attempts = @queries = 0
  end

  %w[v2 v3].each do |channel|
    test "#{channel} checkout reuses the ledger and only a verified query settles the coupon and points" do
      grant_points(1500)
      coupon = voucher
      @row = submit(choice: "coupon", coupon_id: coupon.id, use_points: true)
      expires = @row.expires_at
      assert_equal 26300, @row.amount_due
      install_channel(channel)
      @capture = true
      first = prepare_payment(@row)
      assert_equal "unpaid", @row.payment_status
      number = @row.payment_no
      assert_equal "held", coupon.reload.state
      assert_equal 1500, Points::Book.read(@buyer).held
      @service.update!(price: 44000)
      @settings.update!(settings: @settings.settings.merge("payment_minutes" => 120))
      second = prepare_payment(@row)
      assert_equal first.except("payment_params"), second.except("payment_params")
      assert_equal 1, @attempts
      assert_equal [ number, expires, 26300 ], @row.values_at(:payment_no, :expires_at, :payable)
      install_query(@row) { data(@row) }
      paid = read_payment(@row)
      assert_equal [ "pending_confirmation", "paid", 26300, false ], paid.values_at("status", "payment_status", "paid", "review")
      assert_equal "used", coupon.reload.state
      assert_equal 1, PointOperation.where(kind: "spend").count
      assert_equal paid, read_payment(@row)
      assert_equal 1, @queries
      assert_equal 1, Log.where(action: "appointment.paid").count
      assert_equal 1, Log.where(action: "appointment.prepay").count
      reject_payment(@row)
    end
  end

  test "each segment pays its own agreed amount without rewriting the original payment or buying extra benefits" do
    serving
    original = @row.attributes.slice("checkout", "payment", "payment_no", "paid", "payment_status", "expires_at")
    extra = reserve
    install_channel
    @capture = true
    assert_equal 5000, prepare_payment(extra)["amount_due"]
    assert_equal 0, ledger.minutes
    assert extra.details["extra_hold"]
    install_query(extra) { data(extra) }
    receipt = read_payment(extra)
    assert_equal [ "scheduled", "paid", 5000, false ], receipt.values_at("status", "payment_status", "paid", "extension_review")
    assert_equal receipt, read_payment(extra)
    assert_equal 60, ledger.minutes
    assert_nil extra.details["extra_hold"]
    assert_empty extra.fulfillment
    assert_equal 1, @attempts
    assert_equal 1, @queries
    assert_equal 1, Log.where(action: "appointment.extra_paid").count
    assert_empty MarketingEvent.where(number: extra.order_no)
    assert_equal original, @row.reload.attributes.slice(*original.keys)
  end

  test "payment survives a change in worker eligibility but the segment is not counted" do
    serving
    extra = reserve
    install_channel
    @capture = true
    prepare_payment(extra)
    @worker.update!(status: "disabled")
    reject_payment(extra, status: :not_found)
    install_query(extra) { data(extra) }
    result = read_payment(extra)
    assert_equal [ "paid", 5000, false, true ], result.values_at("payment_status", "paid", "review", "extension_review")
    assert_equal 0, ledger.minutes
    assert_equal "review", extra.details["extension_state"]
    assert_equal 1, @attempts
    assert_equal 1, @queries
  end

  test "cashier cancellation is not a cancellation or settlement and unresolved funds keep the original hold" do
    @row = submit
    install_channel
    @capture = true
    prepare_payment(@row)
    @state = "NOTPAY"
    install_query(@row) { data(@row, state: @state) }
    assert_equal [ "pending_payment", "unpaid", 0, true ], read_payment(@row).values_at("status", "payment_status", "paid", "retry_eligible")
    @state = "USERPAYING"
    assert_equal [ "pending_payment", "paying", nil, false, false ],
      read_payment(@row).values_at("status", "payment_status", "paid", "review", "retry_eligible")
    reject_payment(@row)
    assert_equal "held", @row.assignment.dig("hold", "status")
    assert_equal 1, @attempts
    @state = "SUCCESS"
    assert_equal "paid", read_payment(@row)["payment_status"]
    assert_equal 3, @queries
  end

  test "past the deadline the channel must verify closure before releasing the segment" do
    serving
    extra = reserve
    install_channel
    @capture = true
    prepare_payment(extra)
    @state = "USERPAYING"
    install_query(extra) { data(extra, state: @state) }
    stub_close(extra) { @state = "CLOSED" }
    travel_to extra.expires_at + 1.minute
    reject_payment(extra)
    assert_equal "paying", read_payment(extra)["payment_status"]
    assert extra.details["extra_hold"]
    @state = "NOTPAY"
    result = read_payment(extra)
    assert_equal [ "cancelled", "closed", 0, false ], result.values_at("status", "payment_status", "paid", "review")
    assert_nil extra.details["extra_hold"]
    assert_equal 0, ledger.minutes
    assert_equal "in_service", @row.reload.status
    assert_equal 1, Log.where(action: "appointment.extra_closed").count
    assert_equal 3, @queries
  end

  test "the first payer can be another valid app of the same buyer but every retry follows this payment identity" do
    @row = submit
    original = @row.source
    @mini_program = @apps.last
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    assert_nil @identity.last_sign_in_at
    reject_payment(@row, status: :not_found)
    assert_nil @row.reload.payment_no
    @identity.update!(last_sign_in_at: Time.current)
    install_channel
    @capture = true
    initial = @row.lock_version
    prepare_payment(@row)
    assert_equal original, @row.source
    assert_equal @apps.first.id, @row.app_id
    assert_equal @apps.last.id, @row.payment["app_id"]
    %i[checkout query].each do |action|
      reject_payment(@row, action, body: { version: initial })
      reject_payment(@row, action, app: @apps.first, status: :not_found)
      reject_payment(@row, action, user: @worker, status: :not_found)
    end
    @identity.reload.update!(last_sign_in_at: nil)
    reject_payment(@row, :query, status: :not_found)
    reject_payment(@row, status: :not_found)
    @identity.update!(last_sign_in_at: Time.current)
    install_query(@row) { data(@row) }
    assert_equal "paid", read_payment(@row)["payment_status"]
    assert_equal 1, @attempts
    assert_equal 1, @queries
  end

  test "a wrong segment, parent, agreement, payer or version cannot authorize a channel operation" do
    serving
    extra = reserve
    install_channel("v2")
    parent_version = @row.reload.lock_version
    refute_equal extra.lock_version, parent_version
    reject_payment(extra, body: { version: parent_version })
    reject_payment(extra, :query)
    assert_nil extra.reload.payment_no
    alternate = @apps.last
    UserApp.for_app(alternate).find_by!(user: @buyer).update!(last_sign_in_at: Time.current)
    @capture = true
    prepare_payment(extra)
    original = extra.payment
    %i[checkout query].each do |action|
      reject_payment(extra, action, body: { version: parent_version })
      reject_payment(extra, action, app: alternate, status: :not_found)
      reject_payment(extra, action, number: extra.order_no, status: :not_found)
      [ "payment/#{action}", "supplements/#{@row.order_no}/payment/#{action}",
        "supplements/bad/payment/#{action}" ].each do |suffix|
        send_payment(suffix, { version: extra.lock_version }, number: suffix.start_with?("payment/") ? extra.order_no : @row.order_no,
          status: :not_found)
      end
      [ { "identity_id" => -1 }, { "app_id" => alternate.id }, { "appid" => alternate.appid }, { "payer_id" => "wx_sensitive" } ].each do |change|
        extra.update_column(:payment, original.merge(change))
        reject_payment(extra, action, status: :not_found)
      end
      extra.update_column(:payment, original)
      checkout = extra.checkout
      [ checkout.merge("parent_id" => @row.id.to_s), checkout.merge("parent_id" => -1),
        checkout.deep_merge("agreement" => { "buyer" => { "id" => @other.id } }) ].each do |altered|
        extra.update_column(:checkout, altered)
        reject_payment(extra, action, status: :not_found)
      end
      extra.update_column(:checkout, checkout)
    end
    install_query(extra) { data(extra) }
    read_payment(extra)
    assert_equal 1, @queries
    assert_equal 1, @attempts
  end

  test "JSON has one safe version and never admits client identity, amount, payment, outcome or extra parameters" do
    serving
    extra = reserve
    headers = auth
    [ @row, extra ].product(%i[checkout query]).each do |row, action|
      path = path(route(row, action))
      body = { version: row.reload.lock_version }
      [ {}, [], [ body ], *[ -1, 9_007_199_254_740_992, "1", nil, true, 0.0, {}, [] ].map { |value| { version: value } } ].each do |input|
        reject_payment(row, action, body: input, status: :bad_request, headers: headers)
      end
      %i[paid paid_at amount_cents appid user_id payment_no openid payer_id payment_params client_ip status segment_number].each do |key|
        reject_payment(row, action, body: body.merge(key => "wx_sensitive"), status: :bad_request, headers: headers)
      end
      post path, params: body, headers: headers
      assert_response :bad_request
      post "#{path}?version=1", params: body, headers: headers, as: :json
      assert_response :bad_request
      duplicate = body.to_json.sub("{", '{"version":0,')
      post path, headers: headers.merge("CONTENT_TYPE" => "application/json"), params: duplicate
      assert_response :bad_request
    end
    logs = []
    listener = ->(event) { logs << event.payload[:params] }
    ActiveSupport::Notifications.subscribed(listener, "start_processing.action_controller") do
      reject_payment(extra, body: { version: 0, payment_params: { paySign: "wx_sensitive" }, package: "wx_sensitive",
        payment_no: "wx_sensitive", nonceStr: "wx_sensitive", client_ip: "wx_sensitive" }, status: :bad_request, headers: headers)
    end
    [ logs.fetch(0), request.filtered_parameters ].each do |fields|
      assert_equal [ "[FILTERED]" ] * 5, fields.values_at("payment_params", "package", "payment_no", "nonceStr", "client_ip")
    end
    assert_nil extra.reload.payment_no
  end

  test "all four endpoints protect foreign, revoked, disabled or unauthenticated sessions and demo mode" do
    old = ENV["STARTER_DEMO_MODE"]
    serving
    extra = reserve
    headers = auth
    [ @row, extra ].product(%i[checkout query]).each do |row, action|
      reject_payment(row, action, headers: {}, status: :unauthorized)
      reject_payment(row, action, headers: headers, app: @apps.last, status: :unauthorized)
      reject_payment(row, action, user: @other, status: :not_found)
      reject_payment(row, action, user: @worker, app: @apps.last, status: :not_found)
      ENV["STARTER_DEMO_MODE"] = "1"
      assert_equal "demo_submission_blocked", reject_payment(row, action, status: :unprocessable_content)["code"]
      ENV["STARTER_DEMO_MODE"] = old
    end
    @identity.reload.update!(status: "disabled")
    reject_payment(extra, headers: headers, status: :forbidden)
    @identity.update!(status: "active")
    reject_payment(extra, headers: headers, status: :unauthorized)
    @mini_program.update!(status: "disabled")
    reject_payment(extra, headers: headers, status: :forbidden)
    assert_nil extra.reload.payment_no
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "unconfirmed, zero, overdue and unconfigured bookings cannot create a payment" do
    @row = submit(choice: "coupon", coupon_id: voucher(@service.price).id)
    assert_equal "pending_settlement", @row.status
    %i[checkout query].each { |action| reject_payment(@row, action) }
    assert_nil @row.reload.payment_no
    assert_equal "unpaid", @row.payment_status
    @row = submit(key: "pending", person: nil, at: @at + 15.hours, pending: true)
    assert_equal "coordinating", @row.status
    %i[checkout query].each { |action| reject_payment(@row, action) }
    assert_nil @row.reload.payment_no
    @row = submit(key: "cash", person: nil, at: nil)
    reject_payment(@row, :query)
    reject_payment(@row)
    assert_nil @row.reload.payment_no
    travel_to(@row.expires_at + 1.second) { reject_payment(@row) }
    assert_nil @row.reload.payment_no
    assert_equal 0, Log.where(action: "appointment.prepay").count
  end

  test "lost prepay response only permits reconciliation of the same payment" do
    @row = submit
    install_channel { raise Faraday::TimeoutError, "wx_sensitive" }
    reject_payment(@row)
    number = @row.reload.payment_no
    assert_equal [ "unknown", "review" ], [ @row.payment["issue"], @row.payment_label_key ]
    reject_payment(@row)
    assert_equal 1, @attempts
    install_query(@row) { data(@row) }
    assert_equal "paid", read_payment(@row)["payment_status"]
    assert_equal number, @row.payment_no
    assert_equal 1, @queries
  end

  test "a mismatched receipt or failure to audit rolls back settlement without opening another payment" do
    @row = submit
    install_channel
    prepare_payment(@row)
    @change = "payer"
    install_query(@row) do
      body = data(@row)
      body["payer"]["openid"] = "wx_sensitive" if @change == "payer"
      body["amount"]["total"] += 1 if @change == "amount"
      body
    end
    [ "payer", "amount" ].each do |change|
      @change = change
      reject_payment(@row, :query)
      assert @row.reload.payment_review?
      assert_equal "held", @row.assignment.dig("hold", "status")
      assert_equal 0, @row.paid
      reject_payment(@row)
    end
    @change = nil
    failure = ->(log) { raise Catalog::Error, "wx_sensitive" if log.action == "appointment.paid" }
    begin
      Log.set_callback(:create, :before, failure)
      reject_payment(@row, :query)
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_equal 0, @row.reload.paid
    assert_nil @row.payment["transaction_no"]
    assert_equal 0, MarketingEvent.where(kind: "checkout", action: "settle").count
    assert_equal "paid", read_payment(@row)["payment_status"]
    assert_equal 1, MarketingEvent.where(kind: "checkout", action: "settle").count
    assert_equal 1, @attempts
    assert_equal 4, @queries
  end

  test "wrong cash evidence leaves the payment in review without claiming zero or success" do
    serving
    extra = reserve
    install_channel
    @capture = true
    prepare_payment(extra)
    install_query(extra) do
      payload = data(extra)
      payload["amount"]["payer_total"] -= 1
      payload
    end
    receipt = read_payment(extra)
    assert_equal [ "review", nil, nil, true, false ], receipt.values_at("payment_status", "paid", "paid_at", "review", "extension_review")
    assert_equal "cash", extra.payment["issue"]
    assert extra.details["extra_hold"]
    assert_equal receipt, read_payment(extra)
    reject_payment(extra)
    assert_equal 1, @queries
    assert_equal 0, ledger.minutes
  end

  test "revocation during prepay suppresses cashier credentials and still keeps evidence for reconciliation" do
    @row = submit
    install_channel { @identity.reload.update!(sessions: {}) }
    reject_payment(@row, status: :unauthorized)
    assert_equal "session_expired", response.parsed_body["code"]
    refute_includes response.body, "paySign"
    assert_equal "in_flight", @row.reload.payment["prepay_outcome"]
    assert_equal 1, @attempts
    install_query(@row) { data(@row) }
    assert_equal "paid", read_payment(@row)["payment_status"]
  end

  test "revoking the caller during query prevents disclosure but preserves the verified channel result" do
    @row = submit
    install_channel
    prepare_payment(@row)
    install_query(@row) do
      @identity.reload.update!(sessions: {})
      data(@row)
    end
    reject_payment(@row, :query, status: :unauthorized)
    assert_equal "session_expired", response.parsed_body["code"]
    refute_includes response.body, @row.order_no
    assert_equal "paid", @row.reload.payment_status
    assert_equal "paid", read_payment(@row)["payment_status"]
    assert_equal 1, @queries
  end

  test "drifted service responses cannot leak credentials, change the order, or report a false result" do
    @row = submit
    install_channel
    prepare_payment(@row)
    payment = @row.payment
    [ { "package" => "prepay_id=wx_sensitive" }, { "merchant_id" => "wx_sensitive" },
      { "signType" => "HMAC-SHA256" }, { "paySign" => "wx_sensitive" } ].each do |altered|
      change_payment(:checkout!, ->(result) { result[:payment_params].merge!(altered) }) { reject_payment(@row) }
    end
    change_payment(:checkout!, ->(result) { result[:payment_no] = "wx_sensitive" }) { reject_payment(@row) }
    assert_equal payment, @row.reload.payment
    install_query(@row) { data(@row) }
    change_payment(:query!, ->(result) { result[:paid] = 0 }) { reject_payment(@row, :query) }
    assert_equal "paid", @row.reload.payment_status
    assert_equal @row.amount_due, read_payment(@row)["paid"]
    assert_equal 1, @queries
    assert_equal 1, @attempts
  end

  def change_payment(action, mutation)
    klass = Appointments::Payment
    original = klass.instance_method(action)
    klass.define_method(action) do |*args, **kw|
      original.bind_call(self, *args, **kw).tap { |result| mutation.call(result) }
    end
    yield
  ensure
    klass.define_method(action, original)
  end

  private

  def install_channel(channel = "v3", &during)
    generate_payment_keys
    configure(channel)
    path = channel == "v2" ? "/pay/unifiedorder" : "/v3/pay/transactions/jsapi"
    stub_wechat(channel, :post, path) do |fields|
      @attempts += 1
      order = Order.find_by!(payment_no: fields.fetch("out_trade_no"))
      assert_equal "in_flight", order.payment["prepay_outcome"]
      assert_equal @identity.id, order.payment["identity_id"]
      assert_equal @mini_program.id, order.payment["app_id"]
      if channel == "v2"
        assert_equal order.payable.to_s, fields["total_fee"]
        assert_equal @identity.openid, fields["openid"]
        assert_equal "127.0.0.1", fields["spbill_create_ip"]
      else
        assert_equal order.payable, fields.dig("amount", "total")
        assert_equal @identity.openid, fields.dig("payer", "openid")
      end
      during&.call(order)
      { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay_#{@attempts}" }
    end
  end

  def install_query(order, &block)
    query = lambda do |_params|
      @queries += 1
      block.call
    end
    if order.payment["version"] == "v2"
      stub_wechat("v2", :post, "/pay/orderquery", &query)
    else
      stub_query(order, &query)
    end
  end

  def auth(user = @buyer, app = @mini_program)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def route(row, action = :checkout)
    "#{row == @row ? '' : "supplements/#{row.order_no}/"}payment/#{action}"
  end

  def path(action, app = @mini_program, number = @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/#{action}"
  end

  def send_payment(action, body, app: @mini_program, user: @buyer, headers: nil, number: @row.order_no, status: :ok)
    post path(action, app, number), params: body, headers: headers || auth(user, app), as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    return assert_empty(response.body) if status == :not_found

    result = response.parsed_body
    assert_no_match(/payment_no|payer_id|openid|identity_id|merchant_id|mch_id|config_ref|transaction_no|prepay_expires_at|ticket|phone|contact|patient|private_key|wx_sensitive/, response.body)
    if status == :conflict || status == :bad_request
      assert_equal %w[code message], result.keys.sort
      assert_equal status == :conflict ? "appointment_payment_unavailable" : "invalid_appointment_payment", result["code"]
    end
    result
  end

  def common_fields(row, result)
    row.reload
    assert_equal [ @row.order_no, row == @row ? nil : row.order_no, row.lock_version, row.amount_due, row.expires_at.utc.iso8601(3) ],
      result.values_at("number", "segment_number", "version", "amount_due", "expires_at")
  end

  def prepare_payment(row)
    result = send_payment(route(row), { version: row.reload.lock_version })
    common_fields(row, result)
    assert_equal %w[amount_due expires_at number payment_params segment_number version], result.keys.sort
    params = result.fetch("payment_params")
    assert_equal %w[nonceStr package paySign signType timeStamp], params.keys.sort
    assert_equal "prepay_id=#{row.payment.fetch('prepay_id')}", params.fetch("package")
    assert_match Payments::NUMBER, row.payment_no
    assert_equal 0, row.paid
    assert_nil row.paid_at
    if row.payment["version"] == "v2"
      assert_equal "HMAC-SHA256", params["signType"]
      assert_equal v2_signature(params.except("paySign").merge("appId" => @mini_program.appid)), params["paySign"]
    else
      assert_equal "RSA", params["signType"]
      content = [ @mini_program.appid, params["timeStamp"], params["nonceStr"], params["package"], "" ].join("\n")
      assert @merchant_key.public_key.verify("SHA256", Base64.strict_decode64(params["paySign"]), content)
    end
    result
  end

  def read_payment(row)
    result = send_payment(route(row, :query), { version: row.reload.lock_version })
    common_fields(row, result)
    assert_equal %w[amount_due expires_at extension_review number paid paid_at payment_status retry_eligible review segment_number status version], result.keys.sort
    assert_includes [ true, false ], result["retry_eligible"]
    assert_equal [ "pending_payment", "unpaid" ], result.values_at("status", "payment_status") if result["retry_eligible"]
    assert_equal [ row.status, row.payment_label_key, row.reported_paid, row.paid_at&.utc&.iso8601(3), row.payment_review? ],
      result.values_at("status", "payment_status", "paid", "paid_at", "review")
    result
  end

  def reject_payment(row, action = :checkout, body: nil, status: :conflict, **options)
    send_payment(route(row, action), body || { version: row.reload.lock_version }, status: status, **options)
  end
end
