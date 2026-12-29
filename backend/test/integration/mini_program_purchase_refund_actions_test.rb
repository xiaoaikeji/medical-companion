require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class MiniProgramPurchaseRefundActionsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentService
  include AppointmentRefundChannel

  setup do
    @sent = 0
    @version = "v3"
    @reference = "500000000000000000011"
    @admin = create_authorized_admin!(username: "purchase_manager", role: "super_admin")
  end

  test "fee previews are read only and a repeat across sessions reserves one amount" do
    fee
    auth = headers_for(@buyer)
    proof = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      preview({ intent: "retain", requested_cents: 1200 }, auth: auth)
    end
    assert_equal "fee", proof["kind"]
    assert_equal false, proof["blocked"]
    assert_equal [ 3900, 0, 0, 3900, 1200, 1200 ], proof["cash"].values_at(*cash_keys)
    logged = []
    callback = ->(event) { logged << event.payload[:params].slice("confirmation", "reason") }
    receipt = ActiveSupport::Notifications.subscribed(callback, "start_processing.action_controller") { submit(proof) }
    assert_equal [ "[FILTERED]", "[FILTERED]" ], logged.sole.values_at("confirmation", "reason")
    assert_equal receipt, submit(proof, reason: "  行程调整 ")
    submit(proof, reason: "需要变动", status: :conflict)
    assert_equal 1, @row.reload.refund_items.size
    assert_equal [ "pending", 1200 ], @row.refunds.sole.attributes.values_at("state", "cents")
    assert_equal 1, Log.where(action: "membership.fee").count
    refute_includes @row.refund.to_json, "行程调整"
    second = preview({ intent: "end", requested_cents: 4000 })
    assert_equal [ 1200, 2700, 4000, 2700 ], second["cash"].values_at(*cash_keys.last(4))
    submit(second)
    assert_equal 0, @row.reload.available
    assert_empty Fund.all
  end

  test "retaining without a stated amount requests review and does not approve an entire refund" do
    fee
    proof = preview({ intent: "retain" })
    assert proof["blocked"]
    assert_nil submit(proof)["requested_cents"]
    assert_equal 3900, @row.reload.refunds.sole.cents
    assert_equal "active", @row.state
    assert_equal "requested", @row.refund_items.sole["status"]
  end

  test "a free upgrade can request exit only, with no cash refund or automatic loss of membership" do
    fee
    publish(3100)
    fee("diamond")
    preview({ intent: "retain" }, status: :conflict)
    preview({ intent: "end", requested_cents: 1 }, status: :conflict)
    proof = preview({ intent: "end" })
    assert_equal "fee_exit", proof["kind"]
    assert_equal [ 0, 0, 0, 0, nil, nil ], proof["cash"].values_at(*cash_keys)
    assert_equal submit(proof), submit(proof)
    assert_equal "active", @row.reload.state
    assert_empty @row.refunds
    assert_equal "diamond", Memberships::Account.read(@buyer).current["level"]
  end

  test "a purchase on another app can be reviewed but a proof cannot move to another app, user or purchase" do
    fee
    verify_ownership({ intent: "end" })
  end

  test "another app must get its own proof and the current holder cannot refund a gift" do
    sale
    card = @row.pass_card
    token = Marketing::Passes.gift!(card: card, user: @buyer, number: "give", deadline: 1.hour.from_now)
    Marketing::Passes.receive!(token: token, user: @other)
    verify_ownership({ action: "keep", requested_cents: 500 })
    assert_equal @other, card.reload.holder
  end

  test "partial group preview and request hold the selected shares exactly once" do
    sale
    choice = { action: "revoke_groups", groups: [ { title: "门诊", count: 1 } ], requested_cents: 5000 }
    auth = headers_for(@buyer)
    proof = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) { preview(choice, auth: auth) }
    assert_equal "pass", proof["kind"]
    assert_equal [ { "title" => "门诊", "remaining" => 3, "count" => 1 } ], proof["groups"]
    assert_equal 30000, proof.dig("cash", "reference_cents")
    assert_equal 5000, proof.dig("cash", "suggested_cents")
    receipt = submit(proof)
    assert_equal receipt, submit(proof)
    submit(proof, reason: "补充内容", status: :conflict)
    assert_equal 1, @row.reload.refund_items.size
    assert_equal [ "held", 1 ], @row.pass_card.pass_entries.sole.attributes.values_at("state", "units")
    assert_equal 2, preview(choice).dig("groups", 0, "remaining")
    preview({ action: "void" }, status: :conflict)
    assert_equal 1, Log.where(action: "plan.refund").count
    assert_equal 0, @sent
  end

  test "a covered pass is exit only and no benefit restoration is run by the request" do
    sale(covered: true)
    preview({ action: "keep" }, status: :conflict)
    preview({ action: "void", requested_cents: 1 }, status: :conflict)
    proof = preview({ action: "void" })
    assert_equal "pass_benefit", proof["kind"]
    assert_nil proof.dig("cash", "reference_cents")
    assert_equal 3, proof.dig("groups", 0, "count")
    assert_equal submit(proof), submit(proof)
    assert_equal "paid", @row.reload.state
    assert_nil @row.payment_no
    assert_equal "held", @row.pass_card.pass_entries.sole.state
    assert_equal 0, @sent
  end

  test "only current independent evidence can trigger the original unused whole pass approval" do
    sale
    flow = PassSales::Request
    previous = flow.evidence_reader
    proof = preview({ action: "void" })
    flow.evidence_reader = ->(row) { { payment_no: row.payment_no, purchase_id: row.id, reference: "original", party: "user",
      no_dispute: true, no_complaint: true, no_compensation: true, no_anomaly: true } }
    result = submit(proof)
    assert_equal "approved", result["status"]
    assert_equal result, submit(proof)
    assert_equal "auto_unused", @row.reload.refund_items.sole["decision"]
    refute @row.refund_items.sole["attempted"]
    assert_equal 0, @sent
  ensure
    flow.evidence_reader = previous if flow
  end

  test "a changed reservation invalidates a second proof and an expired or altered proof never submits" do
    fee
    proof = preview({ intent: "end" })
    travel 16.minutes do
      submit(proof, status: :conflict)
    end
    submit(proof.merge("confirmation" => "invalid"), status: :conflict)
    assert_empty @row.reload.refund_items
    submit(preview({ intent: "retain", requested_cents: 400 }))
    submit(proof, status: :conflict)
    assert_equal 1, @row.reload.refund_items.size
  end

  test "pass quote rejects stale shares, duplicate group titles and administrative parameters" do
    sale
    group = { title: "门诊", count: 1 }
    [ {}, { action: "revoke_groups" }, { action: "void", groups: [] }, { action: "keep", requested_cents: nil },
      { action: "keep", requested_cents: 0 }, { action: "keep", requested_cents: 0.5 }, { action: "void", party: "user" },
      { action: "revoke_groups", groups: [ group, group ] }, { action: "revoke_groups", groups: [ group.merge(key: "office") ] },
      { action: "revoke_groups", groups: [ group.merge(title: "office") ] } ].each do |params|
      preview(params, status: :bad_request)
    end
    preview({ action: "revoke_groups", groups: [ group.merge(count: 4) ] }, status: :conflict)
    stale = preview({ action: "void" })
    submit(preview({ action: "revoke_groups", groups: [ group ] }))
    submit(stale, status: :conflict)
    assert_equal 1, @row.reload.refund_items.size
  end

  test "unequal groups with missing reference prices do not invent a suggested amount" do
    sale(missing: true)
    proof = preview({ action: "revoke_groups", groups: [ { title: "代取", count: 2 } ], requested_cents: 8000 })
    assert_nil proof.dig("cash", "reference_cents")
    assert_nil proof.dig("cash", "suggested_cents")
    assert_equal [ [ "代取", 2 ], [ "门诊", 0 ] ].sort, proof["groups"].map { |g| g.values_at("title", "count") }.sort
    assert_equal "requested", submit(proof)["status"]
    assert_equal 2, @row.pass_card.pass_entries.sole.units
  end

  test "inconsistent readback rolls back the request and the pass hold" do
    sale(covered: true)
    proof = preview({ action: "void" })
    flow = PassSales::Request
    original = flow.method(:request!)
    flow.define_singleton_method(:request!) { |*args, **options| original.call(*args, **options).merge("status" => "succeeded") }
    submit(proof, status: :conflict)
    assert_empty @row.reload.refund_items
    assert_empty @row.pass_card.pass_entries
    assert_empty Log.where(action: "plan.refund")
  ensure
    flow.define_singleton_method(:request!, original) if original
  end

  test "demo, lost session and disabled account cannot use a previously granted proof" do
    previous = ENV["STARTER_DEMO_MODE"]
    fee
    auth = headers_for(@buyer)
    proof = preview({ intent: "end" }, auth: auth)
    fields = { confirmation: proof["confirmation"], reason: "行程调整" }
    ENV["STARTER_DEMO_MODE"] = "true"
    post path, headers: auth, params: fields, as: :json
    assert_response :unprocessable_content
    assert_equal "demo_submission_blocked", response.parsed_body["code"]
    ENV["STARTER_DEMO_MODE"] = previous
    MiniProgramSession.new(@apps.first, auth["Authorization"].delete_prefix("Bearer ")).revoke!
    post path, headers: auth, params: fields, as: :json
    assert_response :unauthorized
    valid = headers_for(@buyer)
    @buyer.update!(status: "disabled")
    post path, headers: valid, params: fields, as: :json
    assert_response :forbidden
    assert_empty @row.reload.refund_items
  ensure
    ENV["STARTER_DEMO_MODE"] = previous
  end

  test "a failed audit cannot leave any pending fee or pass reservation" do
    fee
    admin_log_fails("membership.fee") { submit(preview({ intent: "end" }), status: :conflict) }
    assert_empty @row.reload.refund_items
    assert_empty @row.refunds
    sale(covered: true)
    admin_log_fails("plan.refund") { submit(preview({ action: "void" }), status: :conflict) }
    assert_empty @row.reload.refund_items
    assert_empty @row.pass_card.pass_entries
  end

  test "only strict JSON is accepted and invalid reasons leave the ledger alone" do
    fee
    [ { intent: "manual" }, { intent: "end", requested_cents: "1" }, { intent: "end", requested_cents: 10_000_000_000 },
      { intent: "end", approved: true }, { intent: "balance", number: @row.number }, { intent: "end", decision: "approve" } ].each do |input|
      preview(input, status: :bad_request)
    end
    proof = preview({ intent: "end" })
    [ "", nil, "请致电 12345678", "a" * 301 ].each { |reason| submit(proof, reason: reason, status: :bad_request) }
    fields = { confirmation: proof["confirmation"], reason: "行程调整" }
    [ [ path, fields ], [ path + "/preview", { intent: "end" } ] ].each do |endpoint, body|
      post endpoint, params: body, headers: headers_for(@buyer)
      assert_response :bad_request
      post endpoint + "?origin=1", params: body, headers: headers_for(@buyer), as: :json
      assert_response :bad_request
      post endpoint, params: body.merge(user_id: @buyer.id), headers: headers_for(@buyer), as: :json
      assert_response :bad_request
      duplicate = body.to_json.sub("{", %({"#{body.keys.first}":0,))
      post endpoint, params: duplicate, headers: headers_for(@buyer).merge("Content-Type" => "application/json")
      assert_response :bad_request
    end
    assert_empty @row.reload.refund_items
  end

  private

  def cash_keys = %w[paid_cents refunded_cents reserved_cents ceiling_cents requested_cents suggested_cents]

  def admin_log_fails(name)
    callback = ->(entry) { raise Catalog::Error if entry.action == name }
    Log.set_callback(:create, :before, callback)
    yield
  ensure
    Log.skip_callback(:create, :before, callback)
  end

  def verify_ownership(input)
    alternate = @apps.last
    preview(input, user: @other, status: :not_found)
    proof = preview(input, app: alternate)
    submit(proof, status: :conflict)
    post path(alternate), params: { confirmation: proof["confirmation"], reason: "行程调整" }, headers: headers_for(@buyer), as: :json
    assert_response :unauthorized
    submit(proof, user: @other, status: :not_found)
    post path(alternate, @row.id + 10000), params: { confirmation: proof["confirmation"], reason: "行程调整" },
      headers: headers_for(@buyer, alternate), as: :json
    assert_response :not_found
    assert_empty @row.reload.refund_items
    result = submit(proof, app: alternate)
    get path, headers: headers_for(@buyer)
    assert_response :success
    assert_equal result.except("id", "number"), response.parsed_body["items"].sole
  end

  def preview(input, user: @buyer, app: @apps.first, status: :ok, auth: nil)
    post path(app) + "/preview", params: input, headers: auth || headers_for(user, app), as: :json
    assert_response status
    return unless status == :ok
    result = response.parsed_body
    keys = fee? ? %w[blocked intent] : %w[action expired groups occupied used]
    assert_equal (%w[id number kind confirmation cash] + keys).sort, result.keys.sort
    assert_equal (cash_keys + (fee? ? [] : [ "reference_cents" ])).sort, result["cash"].keys.sort
    assert_equal @row.number, result["number"]
    assert_equal @row.id, result["id"]
    assert result["confirmation"].bytesize.between?(1, 65_536)
    assert_includes response.headers["Cache-Control"], "no-store"
    result
  end

  def submit(proof, reason: "行程调整", user: @buyer, app: @apps.first, status: :ok)
    post path(app), params: { confirmation: proof["confirmation"], reason: reason }, headers: headers_for(user, app), as: :json
    assert_response status
    assert_equal "[FILTERED]", request.filtered_parameters["reason"]
    return unless status == :ok
    result = response.parsed_body
    assert_equal %w[id kind number requested_at requested_cents status], result.keys.sort
    assert_equal proof.values_at("id", "kind", "number"), result.values_at("id", "kind", "number")
    assert_equal proof["cash"].slice("requested_cents"), result.slice("requested_cents")
    assert_includes %w[requested approved], result["status"]
    assert_equal Time.iso8601(result["requested_at"]).utc.iso8601(3), result["requested_at"]
    result
  end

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

  def sale(points: false, covered: false, missing: false, number: BusinessNumber.generate)
    group = { title: "门诊", items: [ @service.code ], units: 3,
      names: { @service.code => @service.name }, durations: { @service.code => @service.duration } }
    groups = { office: group }
    groups[:pickup] = group.merge(title: "代取", units: 2, reference_cents: 5000) if missing
    offer = MarketingOffer.create!(name: "安心门诊卡", kind: "plan", enabled: true, terms: {
      groups: groups, unequal: missing, price: 90000, activation: "first", gift: true, days: 90, activate_days: 30, redeem: true })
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

  def headers_for(user, app = @apps.first)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(app = @apps.first, id = @row.id)
    type = fee? ? "membership_purchases" : "pass_purchases"
    "/api/apps/wechat/#{app.appid}/#{type}/#{id}/refunds"
  end
end
