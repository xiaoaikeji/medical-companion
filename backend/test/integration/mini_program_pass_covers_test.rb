require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPassCoversTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @buyer, @other = %w[样本甲 样本乙].map { |name| User.create!(platform: "wechat", nickname: name) }
    @program, @second = %w[passA passB].map do |code|
      app = App.create!(provider: "wechat", appid: code, status: "active")
      [ @buyer, @other ].each do |user|
        UserApp.create!(app: app, user: user, openid: SecureRandom.hex, last_sign_in_at: 1.minute.ago)
      end
      app
    end
    @area = Area.create!(src: "local", src_id: 9857, fullname: "示例市", name: "示例", enabled: true)
    category = Category.create!(name: "门诊陪诊", kind: "service")
    @service = Service.create!(name: "门诊陪同", category: category, price: 21_000, duration: 120,
      enabled: true, rules: { "no_skill_required" => true, "requires_presence" => true })
    terms = { "price" => 36_000, "activation" => "first", "gift" => true, "days" => 90,
      "redeem" => true, "reward_enabled" => true, "activate_days" => 30,
      "groups" => { "private-key" => { "title" => "门诊任选", "items" => [ @service.code ], "units" => 2,
        "durations" => { @service.code => @service.duration } } } }
    @plan = MarketingOffer.create!(name: "双次陪诊套餐", kind: "plan", enabled: true, terms: terms)
    @auth = auth(@buyer, @program)
  end

  test "a fully covered coupon gets one real card, an original receipt and no payment, reward or new purchase on retry" do
    @plan.update!(stock: 1, per_user: 1)
    coupon = voucher(38_000)
    input = selection(coupon)
    post path("quote"), params: input.except(:key), headers: @auth, as: :json
    assert_response :ok
    quote = response.parsed_body
    @capture = true
    data = preview(input)
    assert_equal quote, data.except("confirmation")
    assert_equal [ 36_000, 0, 0 ], data.values_at("discount_cents", "offset_cents", "points")
    unused(coupon)
    request = confirm(input, data)
    result = purchase(request)
    @capture = false
    order = receipt(result)
    assert_equal coupon.id, order.snapshot["coupon_id"]
    assert_nil order.snapshot["payment_deadline"]
    assert_equal [ "used", order.number ], coupon.reload.attributes.values_at("state", "order_number")
    card = order.pass_card
    assert_equal "inactive", card.status
    assert_equal order.paid_at + 30.days, card.activate_by
    assert_equal 1, @plan.allocations.count
    assert_empty PointOperation.where(source: "pass")
    @plan.update!(enabled: false)
    no_writes { assert_equal result, purchase(request) }
    assert_equal 1, PassCard.count
    assert_equal 1, PassPurchase.count
    assert_equal %w[cover reserve settle], MarketingEvent.where(kind: "plan").order(:action).pluck(:action)
    get base + "pass_purchases", headers: @auth
    assert_response :ok
    assert_equal order.id, response.parsed_body["items"].sole["id"]
    get base + "pass_cards", headers: @auth
    assert_response :ok
    assert_equal card.id, response.parsed_body["items"].sole["id"]
    no_writes do
      post base + "pass_purchases/#{order.id}/payment/query", params: { number: order.number }, headers: @auth, as: :json
      assert_response :ok
      assert_equal({ "id" => order.id, "number" => order.number, "state" => "paid", "due" => 0, "retry_allowed" => false }, response.parsed_body)
    end
  end

  test "full points use the real hold and spend once with immediate activation and no channel" do
    @plan.update!(terms: @plan.terms.except("activate_days").merge("activation" => "purchase", "gift" => false))
    full_rate
    grant(40_000)
    input = selection(nil, use: true, key: "pointsOnly")
    @capture = true
    proof = preview(input)
    assert_equal [ nil, 0, 36_000, 36_000 ], proof.values_at("coupon_id", "discount_cents", "points", "offset_cents")
    assert_empty PointOperation.where(source: "pass")
    request = confirm(input, proof)
    result = purchase(request)
    @capture = false
    order = receipt(result)
    assert_equal "active", order.pass_card.status
    assert_equal order.paid_at, order.pass_card.activated_at
    assert_equal order.paid_at + 90.days, order.pass_card.expires_at
    no_writes { assert_equal result, purchase(request) }
    assert_spent(order, 36_000, 4000)
  end

  test "stacking spends the coupon and exact remainder over two lots with no double grant" do
    full_rate
    grant(10_000)
    grant(7000)
    coupon = voucher(20_000)
    input = selection(coupon, key: "both", use: true)
    @capture = true
    proof = preview(input)
    assert_equal [ coupon.id, 20_000, 16_000, 16_000 ], proof.values_at("coupon_id", "discount_cents", "points", "offset_cents")
    request = confirm(input, proof)
    result = purchase(request)
    @capture = false
    assert_equal result, purchase(request)
    order = receipt(result)
    assert_equal order.number, coupon.reload.order_number
    assert_equal 2, PointOperation.find(order.snapshot["hold_id"]).allocation.size
    assert_spent(order, 16_000, 1000)
  end

  test "positive due, missing coverage, a cap or an ineligible coupon never creates a pending sale" do
    grant(100_000)
    coupon = voucher(5000)
    [ selection, selection(nil, use: true), selection(coupon), selection(coupon, use: true) ].each do |input|
      no_writes do
        preview(input, status: :conflict)
        purchase(confirm(input), status: :conflict)
      end
    end
    full_rate
    exclusive = voucher(5000, points: false)
    preview(selection(exclusive, use: true), status: :conflict)
    @plan.update!(terms: @plan.terms.merge("redeem" => false))
    preview(selection(nil, use: true), status: :conflict)
    inactive = voucher(36_000, minimum: 40_000)
    preview(selection(inactive), status: :conflict)
    unused(coupon, exclusive, inactive)
    assert_equal 100_000, Points::Book.read(@buyer).available
  end

  test "the confirmation binds intent, catalogue, area, coupon, role and offer version even if the result is still zero" do
    first, second = voucher(50_000), voucher(50_000)
    another = Area.create!(src: "local", src_id: 9858, fullname: "示例二区", name: "二区", enabled: true)
    input = selection(first)
    request = confirm(input, preview(input))
    [ { key: "another" }, { coupon_id: second.id }, { use_points: true }, { area_id: another.id },
      { confirmation: "0" * 64 }, { version: @plan.lock_version + 1 } ].each do |change|
      purchase(request.merge(change), status: :conflict)
    end
    @service.update!(price: 22_000)
    purchase(request, status: :conflict)
    request = confirm(input, preview(input))
    @plan.update!(terms: @plan.terms.merge("price" => 39_000))
    purchase(request, status: :conflict)
    purchase(request.merge(version: @plan.lock_version), status: :conflict)
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    preview(selection(first), status: :conflict)
    unused(first, second)
  end

  test "expired and newly unavailable coupons, withdrawn areas and a changed ledger invalidate an unused confirmation" do
    coupon = voucher(36_000)
    input = selection(coupon)
    request = confirm(input, preview(input))
    travel 2.days do
      purchase(request, status: :conflict)
    end
    @area.update!(enabled: false)
    purchase(request, status: :unprocessable_content)
    @area.update!(enabled: true)
    Marketing::Coupons.hold!(coupon: coupon, user: @buyer, number: "another", lines: [ { plan: @plan.id, cents: 36_000 } ])
    purchase(request, status: :conflict)
    assert_equal [ "held", "another" ], coupon.reload.attributes.values_at("state", "order_number")
    full_rate
    grant(36_000)
    input = selection(nil, use: true)
    request = confirm(input, preview(input))
    grant(1)
    purchase(request, status: :conflict)
    assert_equal 36_001, Points::Book.read(@buyer).available
    unused
  end

  test "a valid preview cannot spend another person's benefits or follow a switch between apps or logins" do
    coupon = voucher(36_000)
    input = selection(coupon)
    request = confirm(input, preview(input))
    other_app = auth(@buyer, @second)
    new_login = auth(@buyer, @program)
    another = auth(@other, @program)
    purchase(request, headers: {}, status: :unauthorized)
    purchase(request, app: @second, status: :unauthorized)
    purchase(request, app: @second, headers: other_app, status: :conflict)
    purchase(request, headers: new_login, status: :conflict)
    purchase(request, headers: another, status: :conflict)
    preview(input, headers: another, status: :conflict)
    purchase(request, headers: @auth.except("X-Role-Version"), status: :conflict)
    purchase(request, headers: new_login.merge(@auth.slice("X-Role-Version")), status: :conflict)
    MiniProgramSession.new(@program, @auth["Authorization"].delete_prefix("Bearer ")).revoke!
    purchase(request, status: :unauthorized)
    unused(coupon)
  end

  test "switching to staff and back does not restore a confirmation or an old role header" do
    Taker.create!(user: @buyer, area: @area, name: "样本甲", nickname: "示例", phone: "00000", status: 4)
    @auth = auth(@buyer, @program)
    coupon = voucher(36_000)
    input = selection(coupon)
    request = confirm(input, preview(input))
    staff = switch(@auth, "staff")
    preview(input, headers: staff, status: :conflict)
    purchase(request, headers: staff, status: :conflict)
    current = switch(staff, "user")
    purchase(request, status: :conflict)
    purchase(request, headers: current, status: :conflict)
    unused(coupon)
  end

  test "disabled apps, disabled owners, removed sign-in evidence and revoked identities cannot issue a card" do
    coupon = voucher(36_000)
    input = selection(coupon)
    request = confirm(input, preview(input))
    @program.update!(status: "disabled")
    purchase(request, status: :forbidden)
    @program.update!(status: "active")
    binding = UserApp.for_app(@program).find_by!(user: @buyer)
    binding.update!(last_sign_in_at: nil)
    @auth = auth(@buyer, @program)
    purchase(request, status: :not_found)
    binding.reload.update!(last_sign_in_at: Time.current, status: "disabled")
    purchase(request, status: :forbidden)
    @auth = auth(@buyer, @second)
    @buyer.update!(status: "disabled")
    purchase(request, app: @second, status: :forbidden)
    unused(coupon)
  end

  test "each key is scoped to the original buyer across applications, another intent cannot reuse it" do
    first = voucher(36_000)
    second = voucher(36_000)
    alternate = auth(@buyer, @second)
    input = selection(first)
    changed = selection(second)
    original = confirm(input, preview(input))
    other_intent = confirm(changed, preview(changed))
    other_entry = confirm(changed, preview(changed, headers: alternate, app: @second))
    result = purchase(original)
    preview(changed, status: :conflict)
    purchase(other_intent, status: :conflict)
    purchase(other_entry, headers: alternate, app: @second, status: :conflict)
    purchase(original.merge(use_points: true), status: :conflict)
    assert_equal result, purchase(original)
    assert_equal 1, PassPurchase.count
    assert_equal "available", second.reload.state
    other = auth(@other, @program)
    personal = selection(voucher(36_000, buyer: @other))
    independent = confirm(personal, preview(personal, headers: other))
    assert_not_equal result["number"], purchase(independent, headers: other)["number"]
    assert_equal 2, PassCard.count
  end

  test "an account coupon retains its issuer but the quote, original receipt and replay belong to this login's app" do
    coupon = voucher(36_000, app: @second)
    input = selection(coupon)
    post path("quote"), params: input.except(:key), headers: @auth, as: :json
    assert_response :ok
    original = response.parsed_body
    proof = preview(input)
    assert_equal original, proof.except("confirmation")
    request = confirm(input, proof)
    result = purchase(request)
    order = receipt(result)
    assert_equal [ @second.id, order.number, "used" ], coupon.reload.attributes.values_at("app_id", "order_number", "state")
    assert_equal [ @program.id ], order.marketing_events.where(action: %w[reserve cover]).distinct.pluck(:app_id)
    purchase(request, headers: auth(@buyer, @second), app: @second, status: :conflict)
    assert_equal result, purchase(request)
    assert_equal 1, PassCard.count
  end

  test "stock previously quoted to a second buyer and each account's limit are rechecked, but prior results replay" do
    @plan.update!(stock: 2, per_user: 1)
    a, b = voucher(36_000), voucher(36_000)
    first, second = selection(a), selection(b, key: "second")
    one = confirm(first, preview(first))
    two = confirm(second, preview(second))
    result = purchase(one)
    purchase(two, status: :conflict)
    assert_equal result, purchase(one)
    assert_equal 1, @plan.allocations.count
    assert_equal "available", b.reload.state
    other = auth(@other, @program)
    options = selection(voucher(36_000, buyer: @other))
    attempt = confirm(options, preview(options, headers: other))
    orig = { user: @other, offer: @plan }
    reserved = Marketing::Passes.reserve!(**orig, version: @plan.lock_version, number: BusinessNumber.generate,
      app: @program, expected: Marketing::Passes.price(**orig), deadline: 5.minutes.from_now)
    reserved.update!(payment: { "issue" => "unknown" })
    purchase(attempt, headers: other, status: :conflict)
    assert_equal 2, @plan.allocations.count
    assert_equal "reserved", reserved.reload.state
    assert_equal 1, PassCard.count
  end

  test "failures after reserve, card creation and final evidence all roll back stock, coupon and point entries" do
    full_rate
    grant(16_000)
    coupon = voucher(20_000)
    input = selection(coupon, use: true)
    request = confirm(input, preview(input))
    %w[reserve settle cover].each do |action|
      failure = ->(event) { raise Marketing::Error, "private-key" if event.kind == "plan" && event.action == action }
      with_event(failure) { purchase(request, status: :conflict) }
      unused(coupon)
      assert_equal [ 16_000, 0 ], [ Points::Book.read(@buyer).available, Points::Book.read(@buyer).held ]
    end
    result = purchase(request)
    assert_spent(receipt(result), 16_000, 0)
  end

  test "missing or contradictory evidence aborts the entire transaction even if the card has been built" do
    coupon = voucher(36_000)
    input = selection(coupon)
    request = confirm(input, preview(input))
    [ %w[plan settle], %w[plan reserve], %w[coupon settle], %w[coupon hold], %w[plan cover] ].each do |kind, action|
      omit = ->(event) { event.facts = {} if event.kind == kind && event.action == action }
      with_event(omit) { purchase(request, status: :conflict) }
      unused(coupon)
    end
    result = purchase(request)
    assert_equal [ "used", result["number"] ], coupon.reload.attributes.values_at("state", "order_number")
    coupon.update!(state: "available", order_number: nil)
    assert_equal [ "available", nil ], coupon.reload.attributes.values_at("state", "order_number")
    purchase(request, status: :conflict)
    assert_equal result["id"], PassPurchase.sole.id
    assert_equal result["card_id"], PassCard.sole.id
  end

  test "partial JSON, duplicate keys, identity, cash, false confirmation or positional query parameters are rejected" do
    coupon = voucher(36_000)
    input = selection(coupon)
    request = confirm(input, preview(input))
    [ { key: nil }, { key: "" }, { key: "a" * 65 }, { key: "a.b" }, { version: -1 }, { version: "0" }, { area_id: 0 },
      { area_id: 2**53 }, { coupon_id: nil }, { coupon_id: 1.0 }, { coupon_id: "1" }, { use_points: nil },
      { use_points: 1 }, { user_id: 1 }, { app_id: @program.id }, { amount: 0 }, { paid: 0 }, { price: 0 },
      { discount_cents: 36_000 }, { points: 0 }, { receiver: "test" }, { payment_no: "private-key" }, { role_version: "x" } ].each do |change|
      preview(input.merge(change), status: :bad_request)
      purchase(request.merge(change), status: :bad_request)
    end
    input.each_key { |field| preview(input.except(field), status: :bad_request) unless field == :coupon_id }
    request.each_key { |field| purchase(request.except(field), status: :bad_request) unless field == :coupon_id }
    [ nil, "ok", 1, false ].each { |value| purchase(request.merge(confirmed: value), status: :bad_request) }
    [ "f" * 63, "F" * 64, 0, nil ].each { |value| purchase(request.merge(confirmation: value), status: :bad_request) }
    preview(request, status: :bad_request)
    post path("cover") + "?id=2", params: request, headers: @auth, as: :json
    assert_response :bad_request
    post path("cover/preview"), params: input, headers: @auth
    assert_response :bad_request
    post path("cover"), params: request.to_json.sub("{", '{"confirmed":false,'), headers: @auth.merge("Content-Type" => "application/json")
    assert_response :bad_request
    unused(coupon)
  end

  test "only filtered inputs reach instrumentation, a demo never issues a card" do
    previous = ENV["STARTER_DEMO_MODE"]
    coupon = voucher(36_000)
    input = selection(coupon)
    captures = []
    callback = ->(event) { captures << event.payload[:params].slice("key", "confirmation") }
    ActiveSupport::Notifications.subscribed(callback, "start_processing.action_controller") do
      proof = preview(input)
      request = confirm(input, proof)
      ENV["STARTER_DEMO_MODE"] = "true"
      purchase(request, status: :unprocessable_content)
      ENV["STARTER_DEMO_MODE"] = previous
      unused(coupon)
      purchase(request)
      details = MarketingEvent.where(kind: "plan").pluck(:facts, :result, :number).to_json
      refute_includes details, request[:confirmation]
      refute_includes details, input[:key]
    end
    assert_equal [ { "key" => "[FILTERED]" } ] + [ { "key" => "[FILTERED]", "confirmation" => "[FILTERED]" } ] * 2, captures
  ensure
    ENV["STARTER_DEMO_MODE"] = previous
  end

  private

  def auth(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    token = MiniProgramSession.issue!(identity).fetch(:token)
    version = MiniProgramRole.new(identity.reload, token).state.fetch(:role_version)
    { "Authorization" => "Bearer #{token}", "X-Role-Version" => version }
  end

  def switch(headers, role)
    post base + "session/role/#{role}", params: { role_version: headers.fetch("X-Role-Version") }, headers: headers, as: :json
    assert_response :ok
    headers.merge("X-Role-Version" => response.parsed_body.fetch("role_version"))
  end

  def full_rate
    Setting.find_or_initialize_by(key: "points").update!(settings: { cap_bps: 10_000, per_yuan: 100, version: 2 })
  end

  def grant(amount)
    Points::Ledger.new(@buyer).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex,
      app: @program, amount: amount, remark: "虚构赠分")
  end

  def voucher(amount, buyer: @buyer, app: @program, points: true, minimum: 0)
    terms = { plans: [ @plan.id ], scope: "plans", points: points, minimum: minimum, discount: amount, days: 1, channels: [ "claim" ] }
    offer = MarketingOffer.create!(name: "套餐用券", kind: "coupon", enabled: true, terms: terms)
    Marketing::Coupons.issue!(offer: offer, user: buyer, app: app, number: SecureRandom.hex, source: "claim", version: offer.lock_version)
  end

  def with_event(callback)
    MarketingEvent.set_callback(:create, :before, callback)
    yield
  ensure
    MarketingEvent.skip_callback(:create, :before, callback)
  end

  def no_writes(&block) = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i, &block)
  def base(app = @program) = "/api/apps/wechat/#{app.appid}/"
  def path(action, app = @program) = base(app) + "pass_offers/#{@plan.id}/#{action}"

  def selection(coupon = nil, key: "card_test_01", use: false)
    { area_id: @area.id, version: @plan.lock_version, coupon_id: coupon&.id, use_points: use, key: key }.compact
  end

  def confirm(input, proof = { "confirmation" => "b" * 64 })
    input.merge(confirmation: proof.fetch("confirmation"), confirmed: true)
  end

  def preview(input, **options)
    result = nil
    no_writes { result = exercise("cover/preview", input, **options) }
    return unless result
    assert_equal %w[area_id confirmation coupon_id discount_cents due_cents offer offset_cents points], result.keys.sort
    assert_equal 0, result["due_cents"]
    assert_match(/\A[0-9a-f]{64}\z/, result["confirmation"])
    assert_equal input[:coupon_id], result["coupon_id"] if input[:coupon_id]
    assert_equal @plan.id, result["offer"]["id"]
    assert_equal @plan.lock_version, result["offer"]["version"]
    result
  end

  def purchase(input, **options)
    result = exercise("cover", input, **options)
    return unless result
    assert_equal %w[card_id covered_at due_cents id number offer_id paid_cents status version], result.keys.sort
    assert_equal [ @plan.id, "covered", 0, 0 ], result.values_at("offer_id", "status", "due_cents", "paid_cents")
    assert_match(BusinessNumber::FORMAT, result["number"])
    assert_equal Time.iso8601(result["covered_at"]).utc.iso8601(3), result["covered_at"]
    result
  end

  def exercise(action, input, headers: @auth, app: @program, status: :ok)
    post path(action, app), params: input, headers: headers, as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/private-key|identity_id|openid|payment_no|payment_deadline|mch_id|receiver|hold_id|user_id|role_version|ticket|pass_purchase_id|stock|per_user|transaction_no|authorization/i, response.body)
    refute_includes response.body, "appid" unless status == :forbidden
    return unless status == :ok
    response.parsed_body
  end

  def unused(*coupons)
    assert_empty PassPurchase.all
    assert_empty PassCard.all
    assert_empty MarketingEvent.where(kind: "plan")
    assert_empty PointOperation.where(source: "pass")
    coupons.each do |coupon|
      assert_equal "available", coupon.reload.state
      assert_nil coupon.order_number
    end
  end

  def receipt(result)
    order = PassPurchase.sole
    assert_equal [ order.id, order.number, order.lock_version, order.paid_at.utc.iso8601(3), order.pass_card.id ],
      result.values_at("id", "number", "version", "covered_at", "card_id")
    assert_equal [ @buyer.id, @program.id, @plan.id, "paid", 0, 0, nil, {} ],
      [ order.user_id, order.app_id, order.marketing_offer_id, order.state, order.payable, order.paid, order.payment_no, order.payment ]
    assert_equal @buyer.id, order.pass_card.holder_id
    assert_equal order.pass_card.id, PassSales::Plan.new(order).verify!.card.id
    assert_empty Order.all
    assert_empty Fund.all
    assert_empty MembershipRecord.all
    assert_empty PointOperation.where(source: "pass", kind: "grant")
    order
  end

  def assert_spent(order, amount, balance)
    hold, spend = PointOperation.where(source: "pass").order(:id).to_a
    assert_equal 2, PointOperation.where(source: "pass").count
    assert_equal [ "hold", "spend", amount, amount, hold.id, hold.id ],
      [ hold.kind, spend.kind, hold.amount, spend.amount, spend.reference_id, order.snapshot["hold_id"] ]
    assert_equal order.paid_at, spend.paid_at
    assert_equal [ balance, 0 ], [ Points::Book.read(@buyer).available, Points::Book.read(@buyer).held ]
  end
end
