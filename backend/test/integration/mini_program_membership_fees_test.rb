require "test_helper"
require_relative "../support/wechat_http_test"
require_relative "../support/wechat_pay_protocol"

class MiniProgramMembershipFeesTest < ActionDispatch::IntegrationTest
  include WechatHttpTest
  include WechatPayProtocol

  setup do
    install_wechat_stubs
    @stubs.post("/v3/pay/transactions/jsapi") { flunk "确认购买不能提前调起支付" }
    generate_payment_keys
    settings = WechatPaySettings.new
    assert settings.save(payment_settings("v3").merge("revision" => settings.revision), actor: nil)
    @program, @second = %w[榕城陪诊 江南陪诊].map do |name|
      App.create!(provider: "wechat", appid: "wx#{SecureRandom.hex(8)}", status: "active", nickname: name)
    end
    @buyer = User.create!(platform: "wechat", nickname: "春兰")
    @identity = bind(@buyer, @program)
    @token = issue(@identity)
    @admin = create_authorized_admin!(username: "member_guide")
    publish
  end

  teardown { remove_wechat_stubs }

  test "a quote creates no purchase, pending receipt replays on a second device, and history has one fee" do
    offer = assert_no_difference([ "MembershipRecord.count", "MembershipEvent.count", "Log.count" ]) { quote }
    assert_equal({ "target" => "silver", "title" => "白银会员", "mode" => "difference", "price" => 3900, "credit" => 0, "due" => 3900 }, offer["offer"])
    second = quote
    refute_equal offer["confirmation"], second["confirmation"]
    logged = []
    record = ->(event) { logged << event.payload[:params]["confirmation"] }
    result = ActiveSupport::Notifications.subscribed(record, "start_processing.action_controller") { confirm(offer) }
    assert_equal "[FILTERED]", logged.sole
    assert_equal "created", result["state"]
    assert_equal result, confirm(offer, token: issue(@identity))
    confirm(second, status: :conflict)
    row = MembershipRecord.fees.sole
    assert_equal @buyer, row.user
    assert_equal @program, row.app
    assert_equal @identity.id, row.fee.fetch("identity_id")
    assert_nil row.payment_no
    assert_nil row.paid
    assert_equal({}, row.payment)
    assert row.expires_at.future?
    assert_equal "basic", account.current["source"]
    assert_equal 1, MembershipEvent.where(action: "confirm").count
    get path, headers: headers
    assert_response :ok
    assert_equal result, response.parsed_body["items"].sole.slice(*result.keys)
  end

  test "the fee service first applies a free promotion without selling a membership" do
    MembershipRecord.create!(user: @buyer, kind: "service", state: "completed", number: "visit", cents: 8000)
    assert_equal "basic", account.current["level"]
    offer = assert_difference("MembershipEvent.where(action: 'publish').count", 1) { quote("gold") }
    assert_equal [ "silver", "auto" ], account.current.values_at("level", "source")
    assert_equal [ 9900, 0, 9900 ], offer["offer"].values_at("price", "credit", "due")
    quote("silver", status: :conflict)
    assert_empty MembershipRecord.fees
    assert_equal 1, Log.where(action: "membership.publish").count
    assert_equal 9900, confirm(offer)["due"]
  end

  test "a lower target price still requires explicit confirmation before the zero balance is applied once" do
    paid_silver
    @stubs.clear
    publish(gold: 3000)
    proof = quote("gold")
    assert_equal [ 3000, 3000, 0 ], proof["offer"].values_at("price", "credit", "due")
    assert_equal "silver", account.current["level"]
    receipt = assert_difference("Log.where(action: 'membership.confirm').count", 1) { confirm(proof) }
    assert_equal "active", receipt["state"]
    assert_equal receipt, confirm(proof)
    assert_equal [ "gold", "paid", receipt["number"] ], account.current.values_at("level", "source", "purchase")
    assert_equal 2, MembershipRecord.fees.count
    new_row = MembershipRecord.find(receipt["id"])
    assert_equal 0, new_row.paid
    assert_nil new_row.expires_at
    assert_nil new_row.payment_no
    assert_equal({}, new_row.payment)
    assert_equal({ "count" => 0, "amount" => 0 }, account.progress)
  end

  test "credit comes only from the original payment, full price does not inherit it" do
    paid_silver
    proof = quote("gold")
    assert_equal [ "difference", 9900, 3900, 6000 ], proof["offer"].values_at("mode", "price", "credit", "due")
    publish(mode: "full")
    confirm(proof, status: :conflict)
    full = quote("gold")
    assert_equal [ "full", 0, 9900 ], full["offer"].values_at("mode", "credit", "due")
    assert_equal 9900, confirm(full)["due"]
  end

  test "same app has no cross-account use, same buyer has no cross-app use before or after confirmation" do
    other = issue(bind(User.create!(platform: "wechat"), @program))
    alternate = issue(bind(@buyer, @second))
    proof = quote
    2.times do |attempt|
      confirm(proof, token: other, status: :conflict)
      confirm(proof, app: @second, token: alternate, status: :conflict)
      confirm(proof, app: @second, status: :unauthorized)
      assert_equal attempt, MembershipRecord.fees.count
      confirm(proof) if attempt.zero?
    end
  end

  test "expired, altered, and raw fee tickets cannot be used" do
    proof = quote
    raw = MembershipFees::Purchase.quote(Patients::Session.new(app: @program, token: @token), "silver").fetch("ticket")
    [ raw, "changed" + proof["confirmation"] ].each { |value| confirm({ "confirmation" => value }, status: :conflict) }
    travel 15.minutes + 1.second do
      confirm(proof, status: :conflict)
    end
    assert_empty MembershipRecord.fees
  end

  test "the original general purpose flow remains separate in both directions" do
    proof = quote
    legacy = api_mini_program_membership_path(@program.appid)
    get quote_api_mini_program_membership_path(@program.appid, target: "silver"), headers: headers
    assert_response :ok
    generic = response.parsed_body
    confirm(generic, status: :conflict)
    post legacy, params: proof.slice("confirmation"), headers: headers, as: :json
    assert_response :conflict
    assert_empty MembershipRecord.all
    post legacy, params: generic.slice("confirmation"), headers: headers
    assert_response :success
    assert_nil MembershipRecord.sole.app_id
    assert_empty MembershipRecord.fees
  end

  test "repricing, disabled target and newly earned qualification invalidate stale proofs" do
    proof = quote("gold")
    publish(gold: 9901)
    confirm(proof, status: :conflict)
    revised = quote("gold")
    publish(enabled: false)
    confirm(revised, status: :conflict)
    quote("gold", status: :conflict)
    silver = quote
    Memberships::Account.write(@buyer) { |member| member.complete!(number: "new-visit", kind: "service", cents: 8100) }
    confirm(silver, status: :conflict)
    assert_equal "auto", account.current["source"]
    assert_empty MembershipRecord.fees
  end

  test "a changed or expired record is never reported as a newly created payable receipt" do
    Setting.create!(key: "booking", settings: { "payment_minutes" => 1 })
    proof = quote
    confirm(proof)
    row = MembershipRecord.fees.sole
    travel 61.seconds do
      confirm(proof, status: :conflict)
    end
    row.update!(payment: { issue: "cash" })
    confirm(proof, status: :conflict)
    row.update!(state: "paying", payment: {})
    confirm(proof, status: :conflict)
    row.update!(state: "created", data: row.data.merge("price" => 999))
    confirm(proof, status: :conflict)
    assert_equal 1, MembershipRecord.fees.count
    assert_equal 1, MembershipEvent.where(action: "confirm").count
  end

  test "the confirmation is refused when the binding is lost or the feature is disabled" do
    proof = quote
    MiniProgramSession.new(@program, @token).revoke!
    quote(status: :unauthorized)
    confirm(proof, status: :unauthorized)
    @token = issue(@identity.reload)
    original = Memberships.policy
    begin
      Memberships.policy = nil
      quote(status: :not_found)
      confirm(proof, status: :not_found)
    ensure
      Memberships.policy = original
    end
    @buyer.update!(status: "disabled")
    confirm(proof, status: :forbidden)
    @program.update!(status: "disabled")
    quote(status: :forbidden)
    assert_empty MembershipRecord.fees
  end

  test "only a single named JSON field is allowed and both operations require the buyer outside demo" do
    proof = quote
    [ [ path + "/quote", "target", "silver" ], [ path, "confirmation", proof["confirmation"] ] ].each do |endpoint, key, value|
      input = { key => value }
      post endpoint, params: input, as: :json
      assert_response :unauthorized
      post endpoint, params: input, headers: headers
      assert_response :bad_request
      post endpoint + "?x=1", params: input, headers: headers, as: :json
      assert_response :bad_request
      [ input.merge("cents" => 1), input.merge("user_id" => @buyer.id), {}, { key => 1 }, { key => [] },
        { key => "" }, { key => nil }, { key => "x" * 8193 } ].each do |body|
        post endpoint, params: body, headers: headers, as: :json
        assert_response :bad_request
        assert_equal "invalid_membership_purchase", response.parsed_body["code"]
      end
      duplicate = %({"#{key}":"extra","#{key}":#{value.to_json}})
      post endpoint, params: duplicate, headers: headers.merge("Content-Type" => "application/json")
      assert_response :bad_request
      with_demo do
        post endpoint, params: input, headers: headers, as: :json
        assert_response :unprocessable_content
        assert_equal "demo_submission_blocked", response.parsed_body["code"]
      end
    end
    assert_empty MembershipRecord.all
  end

  test "an invalid payment window rolls back the order and confirmation event, retry works after correction" do
    proof = quote
    invalid = Setting.create!(key: "booking", settings: { "payment_minutes" => 0 })
    confirm(proof, status: :conflict)
    assert_empty MembershipRecord.all
    assert_empty MembershipEvent.all
    invalid.update!(settings: { "payment_minutes" => 5 })
    assert_equal "created", confirm(proof)["state"]
  end

  test "the original fee service verifies its own ticket even when the outer transport is authentic" do
    flow = MembershipFees::Purchase
    original = flow.method(:quote)
    flow.define_singleton_method(:quote) { |*args| original.call(*args).merge("ticket" => "invalid") }
    proof = quote
    confirm(proof, status: :conflict)
    assert_empty MembershipRecord.fees
    assert_empty MembershipEvent.all
  ensure
    flow.define_singleton_method(:quote, original) if original
  end

  test "zero-due confirmation rolls back when its audit cannot be written" do
    paid_silver
    publish(gold: 3000)
    proof = quote("gold")
    callback = ->(entry) { raise Memberships::Conflict if entry.action == "membership.confirm" }
    Log.set_callback(:create, :before, callback)
    assert_no_difference([ "Log.count", "MembershipRecord.count", "MembershipEvent.count" ]) do
      confirm(proof, status: :conflict)
    end
    assert_equal "silver", account.current["level"]
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "a mismatched persisted receipt rejects the entire confirmation" do
    proof = quote
    flow = MembershipFees::Purchase
    original = flow.method(:confirm!)
    flow.define_singleton_method(:confirm!) do |*args, **options|
      original.call(*args, **options).tap { |row| row.update!(fee: row.fee.except("confirmed_at")) }
    end
    confirm(proof, status: :conflict)
    assert_empty MembershipRecord.all
    assert_empty MembershipEvent.all
  ensure
    flow.define_singleton_method(:confirm!, original) if original
  end

  private

  def bind(user, app) = UserApp.create!(user: user, app: app, openid: SecureRandom.hex, last_sign_in_at: Time.current)
  def issue(identity) = MiniProgramSession.issue!(identity).fetch(:token)
  def headers(token = @token) = { "Authorization" => "Bearer #{token}" }
  def path(app = @program) = api_mini_program_membership_purchases_path(app.appid)
  def account = Memberships::Account.read(@buyer)

  def publish(mode: "difference", gold: 9900, enabled: true)
    levels = %w[silver gold].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[白银会员 黄金会员][i], "enabled" => i.zero? || enabled, "rank" => i + 1, "auto" => true,
        "count" => i + 1, "plan" => "plan-#{code}", "price" => [ 3900, gold ][i] }
    end
    Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version, basis: "count", mode: mode, levels: levels)
  end

  def quote(target = "silver", status: :ok)
    post path + "/quote", params: { target: target }, headers: headers, as: :json
    assert_response status
    return unless status == :ok
    result = response.parsed_body
    assert_equal %w[confirmation offer], result.keys.sort
    assert_equal %w[credit due mode price target title], result["offer"].keys.sort
    assert_equal target, result["offer"]["target"]
    assert result["confirmation"].bytesize.between?(1, 8192)
    assert_includes response.headers["Cache-Control"], "no-store"
    result
  end

  def confirm(proof, token: @token, app: @program, status: :ok)
    post path(app), params: proof.slice("confirmation"), headers: headers(token), as: :json
    assert_response status
    assert_equal "[FILTERED]", request.filtered_parameters["confirmation"]
    if status == :conflict
      assert_equal "membership_purchase_unavailable", response.parsed_body["code"]
    end
    return unless status == :ok
    result = response.parsed_body
    assert_equal %w[credit due id number price state title], result.keys.sort
    assert_match BusinessNumber::FORMAT, result["number"]
    assert_predicate result["id"], :positive?
    assert_equal proof["offer"].slice("title", "price", "credit", "due"), result.slice("title", "price", "credit", "due")
    result
  end

  def with_demo
    previous = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "true"
    yield
  ensure
    ENV["STARTER_DEMO_MODE"] = previous
  end

  # Supply a pre-existing, paid source for credit without any network adapter.
  def paid_silver
    proof = quote
    row = MembershipRecord.find(confirm(proof)["id"])
    MembershipFees::Account.owner(Patients::Session.new(app: @program, token: @token)) { |member| member.prepare!(number: row.number) }
    row.reload.update!(payment_no: "1" * 20, payment: { channel: "wechat", identity_id: @identity.id, payer_id: @identity.openid,
      app_id: @program.id, appid: @program.appid, config_ref: "sample", version: "v3", mch_id: "local", prepay_attempted: true })
    MembershipFees::Payment.with_payment(row.payment_no) do |receiver|
      receiver.apply!(kind: :payment, state: "SUCCESS", paid_cents: row.cents, paid_at: Time.current, transaction_id: "2" * 22)
    end
    assert_equal "paid", account.current["source"]
  end
end
