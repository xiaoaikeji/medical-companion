require "test_helper"
require "active_record/testing/query_assertions"

class MiniProgramPassGiftsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @program, @other_app = %w[city care].map { |appid| App.create!(provider: "wechat", appid: appid, status: "active", appsecret: SecureRandom.hex) }
    @buyer, @friend, @other = %w[一禾 向南 以宁].map { |name| User.create!(platform: "wechat", nickname: name) }
    @auth, @guest, @visitor = [ @buyer, @friend, @other ].map { |user| issue(user) }
    @other_auth = issue(@buyer, @other_app)
    @other_guest = issue(@friend, @other_app)
    @admin = create_authorized_admin!(username: "gift_operator", role: "operator")
    category = Category.create!(kind: "service", name: "门诊")
    @service = Service.create!(name: "门诊陪诊", category: category, price: 22000, duration: 120, enabled: true,
      rules: { no_skill_required: true, requires_presence: true })
    @offer = MarketingOffer.new(kind: "plan")
    group = { "title" => "门诊", "items" => [ @service.code ], "units" => "2", "minutes" => "120" }
    input = { "name" => "门诊陪诊双次卡", "version" => "0", "enabled" => "1", "activation" => "first", "gift" => "1",
      "price" => "360", "reason" => "门诊活动", "days" => "90", "groups" => { "0" => group } }
    Marketing::Configuration.save!(@offer, input, actor: @admin)
    @card = buy
    @order = @card.pass_purchase
  end

  test "the owner clearly confirms the original terms and only the authenticated recipient receives this very card" do
    @service.update!(name: "临时活动门诊", duration: 140)
    original = @order.reload.attributes
    balances = [ PassCard.count, PassEntry.count, Coupon.count, Fund.count, PointOperation.count ]
    proof = no_writes { exercise("preview") }
    assert_equal 24, proof["gift_hours"]
    assert_equal({ "name" => "门诊陪诊双次卡", "activation" => "first", "days" => 90, "activate_by" => nil,
      "groups" => [ { "title" => "门诊", "units" => 2, "remaining" => 2, "duration_minutes" => 120,
                      "services" => [ { "name" => "门诊陪诊", "duration_minutes" => 120 } ] } ] }, proof["terms"])
    exercise("status", status: :not_found)
    sent = exercise("gift", confirm(proof))
    assert_equal "pending", sent["status"]
    assert_equal "gifting", @card.reload.status
    assert_equal @buyer, @card.holder
    assert_nil @card.activated_at
    assert_equal 1, gifts.count
    exercise("gift", confirm(proof), status: :conflict)
    exercise("preview", status: :conflict)
    exercise("receipt", share(sent), auth: @guest, status: :not_found)
    invite = no_writes { exercise("inspect", share(sent), auth: @guest) }
    assert_equal proof["terms"], invite["terms"]
    assert_equal sent["expires_at"], invite["expires_at"]
    assert_equal @buyer, @card.reload.holder
    claimed = exercise("receive", share(sent).merge(confirm(invite)), auth: @guest)
    assert_equal({ "id" => @card.id, "status" => "claimed" }, claimed)
    assert_equal claimed, no_writes { exercise("receipt", share(sent), auth: @guest) }
    assert_equal @friend, @card.reload.holder
    assert_nil @card.activated_at
    assert_nil @card.gift_key
    assert_equal [ 2 ], @card.remaining.values
    assert_equal original, @order.reload.attributes
    assert_equal balances, [ PassCard.count, PassEntry.count, Coupon.count, Fund.count, PointOperation.count ]
    assert_equal "claimed", exercise("status")["status"]
    checked = no_writes { exercise("purchase_status", auth: @other_auth, app: @other_app) }
    assert_equal "claimed", checked["status"]
    exercise("purchase_status", auth: @guest, status: :not_found)
    exercise("receipt", share(sent), auth: @visitor, status: :not_found)
    exercise("receipt", share(sent), status: :not_found)
    exercise("preview", auth: @guest, status: :not_found)
    exercise("status", auth: @guest, status: :not_found)
    exercise("withdraw", confirm(sent), status: :conflict)
    exercise("receive", share(sent).merge(confirm(invite)), auth: @guest, status: :not_found)
    exercise("inspect", share(sent), auth: @visitor, status: :not_found)
    assert_equal %w[gift receive], history
    get base_path + "pass_cards", headers: @guest
    assert_equal @card.id, response.parsed_body["items"].sole["id"]
    get base_path + "pass_cards", headers: @auth
    assert_empty response.parsed_body["items"]
  end

  test "withdraw is repeatable and invalidates already opened shares without touching a new gift" do
    proof = exercise("preview")
    initial = exercise("gift", confirm(proof))
    first = gifts.sole
    open_page = inspect_share(initial)
    deadline = @card.reload.gift_until
    travel 5.minutes do
      status = no_writes { exercise("purchase_status") }
      assert_equal initial["expires_at"], status["expires_at"]
      assert_equal deadline, @card.reload.gift_until
      exercise("withdraw", confirm(initial), auth: @guest, status: :not_found)
      closed = exercise("withdraw", confirm(status))
      assert_equal "revoked", closed["status"]
      assert_equal closed, exercise("withdraw", confirm(initial))
      exercise("gift", confirm(proof), status: :conflict)
      assert_nil @card.reload.gift_key
      assert_equal "inactive", @card.status
      exercise("receive", open_page, auth: @guest, status: :not_found)
      current = send_gift
      refute_equal first.number, @card.reload.gift_key
      assert_equal closed, exercise("withdraw", confirm(initial))
      travel_to deadline
      assert_nil PassGiftExpiry.call(first.id)
      assert_equal "pending", exercise("status")["status"]
      exercise("receive", open_page, auth: @guest, status: :not_found)
      exercise("inspect", share(status), auth: @guest, status: :not_found)
      exercise("receive", inspect_share(current), auth: @guest)
      assert_equal %w[gift withdraw gift receive], history
    end
  end

  test "configured deadline starts on confirmation, not preview, and is capped by activation" do
    freeze_time
    config = Setting.create!(key: "marketing_plan", settings: { gift_hours: 8 })
    proof = exercise("preview")
    assert_equal 8, proof["gift_hours"]
    config.update!(settings: { gift_hours: 6 })
    exercise("gift", confirm(proof), status: :conflict)
    first = exercise("preview")
    travel 1.hour
    sent = exercise("gift", confirm(first))
    assert_equal 6.hours.from_now.utc.iso8601(3), sent["expires_at"]
    exercise("withdraw", confirm(sent))
    proof = exercise("preview")
    @card.reload.update!(activate_by: 5.hours.from_now)
    exercise("gift", confirm(proof), status: :conflict)
    sent = send_gift
    assert_equal @card.activate_by.utc.iso8601(3), sent["expires_at"]
    old = inspect_share(sent)
    travel_to @card.activate_by
    no_writes do
      assert_equal "expired", exercise("status")["status"]
      exercise("inspect", share(sent), auth: @guest, status: :not_found)
      exercise("receive", old, auth: @guest, status: :not_found)
    end
    assert_equal %w[gift withdraw gift], history
    exercise("withdraw", confirm(sent), status: :conflict)
    2.times { PassGiftExpiryWorker.new.perform(gifts.last.id) }
    assert_equal %w[gift withdraw gift gift_expired], history
    assert_equal @buyer, @card.reload.holder
    assert_nil @card.gift_until
    assert_equal "expired", @card.status
    exercise("preview", status: :conflict)
  end

  test "an expired unswept gift can be replaced and its task cannot modify the new round" do
    first = send_gift
    old = gifts.sole
    travel_to @card.reload.gift_until + 1.minute
    second = send_gift
    assert_equal %w[gift gift_expired gift], history
    PassGiftExpiryWorker.new.perform(old.id)
    exercise("withdraw", confirm(first), status: :conflict)
    exercise("inspect", share(first), auth: @guest, status: :not_found)
    assert_equal second["expires_at"], exercise("status")["expires_at"]
    assert_equal "gifting", @card.reload.status
  end

  test "the issuing app, owner, claimant and round bind their own confirmations" do
    proof = exercise("preview")
    exercise("gift", confirm(proof), auth: @guest, status: :not_found)
    exercise("gift", confirm(proof), app: @other_app, auth: @other_auth, status: :conflict)
    exercise("gift", confirm(proof), id: buy.id, status: :conflict)
    sent = exercise("gift", confirm(proof))
    exercise("inspect", share(sent), status: :not_found)
    exercise("inspect", share(sent), app: @other_app, auth: @guest, status: :unauthorized)
    exercise("inspect", share(sent), app: @other_app, auth: @other_guest, status: :not_found)
    from_other = exercise("status", auth: @other_auth, app: @other_app)
    assert_equal sent["expires_at"], from_other["expires_at"]
    from_other_preview = exercise("inspect", share(from_other), auth: @other_guest, app: @other_app)
    input = inspect_share(sent)
    exercise("receive", input, auth: @visitor, status: :conflict)
    exercise("receive", input.merge(confirm(sent)), auth: @guest, status: :conflict)
    exercise("receive", input.merge(confirm(from_other_preview)), auth: @guest, status: :conflict)
    exercise("receive", input.merge(share(exercise("status"))), auth: @guest, status: :conflict)
    exercise("withdraw", confirm(from_other), status: :conflict)
    assert_equal @buyer, @card.reload.holder
    exercise("receive", input, auth: @guest)
    assert_equal "claimed", exercise("status", auth: @other_auth, app: @other_app)["status"]
  end

  test "revoked sessions and disabled users or applications stop the transfer" do
    sent = send_gift
    input = inspect_share(sent)
    exercise("receive", input, auth: {}, status: :unauthorized)
    @program.update!(status: "disabled")
    exercise("receive", input, auth: @guest, status: :forbidden)
    @program.update!(status: "active")
    @buyer.update!(status: "disabled")
    exercise("receive", input, auth: @guest, status: :not_found)
    @buyer.update!(status: "active")
    @friend.update!(status: "disabled")
    exercise("receive", input, auth: @guest, status: :forbidden)
    @friend.update!(status: "active")
    exercise("receive", input, auth: @guest, status: :unauthorized)
    exercise("withdraw", confirm(sent), status: :unauthorized)
    assert_equal %w[gift], history
    assert_equal @buyer, @card.reload.holder
  end

  test "activation, reservations, pending refunds or damage prevent a transfer" do
    bucket = @card.groups.keys.sole
    attrs = { kind: "use", user: @buyer, number: "hold", state: "held", bucket: bucket, units: 1 }
    input = exercise("preview")
    entry = @card.pass_entries.create!(attrs)
    exercise("preview", status: :conflict)
    exercise("gift", confirm(input), status: :conflict)
    entry.update!(state: "returned")
    exercise("preview", status: :conflict)
    entry.update!(state: "closed")
    @card.update!(activated_at: Time.current, expires_at: 30.days.from_now)
    exercise("preview", status: :conflict)
    @card.update!(activated_at: nil, expires_at: nil)
    @order.update!(refund: { items: [ { status: "requested" } ] })
    exercise("preview", status: :conflict)
    @order.update!(refund: {})
    sent = send_gift
    decision = inspect_share(sent)
    @order.update!(refund: { items: [ { status: "requested" } ] })
    exercise("receive", decision, auth: @guest, status: :conflict)
    exercise("withdraw", confirm(sent))
    @order.update!(refund: {})
    original = @order.snapshot.deep_dup
    invalid = original.deep_dup
    invalid["groups"][bucket].delete("names")
    [ invalid, original.merge("gift" => false), original.merge("gift" => "1"), original.merge("activation" => "purchase") ].each do |rules|
      PassPurchase.where(id: @order.id).update_all(snapshot: rules)
      exercise("preview", status: :conflict)
    end
    assert_equal %w[gift withdraw], history
  end

  test "unproven gifts and mismatched original or final events never authorize a claim" do
    sent = send_gift
    input = inspect_share(sent)
    event = gifts.sole
    MarketingEvent.where(id: event.id).update_all(facts: event.facts.merge("card" => @card.id + 1))
    exercise("receive", input, auth: @guest, status: :conflict)
    exercise("status", status: :conflict)
    assert_equal @buyer, @card.reload.holder
    assert_equal %w[gift], history
  end

  test "the original purchase lookup is read only and distinguishes the purchase id from the card id" do
    draft = Marketing::Passes.price(offer: @offer, user: @buyer)
    Marketing::Passes.reserve!(offer: @offer, user: @buyer, app: @program, number: BusinessNumber.generate,
      version: @offer.lock_version, expected: draft)
    @card = buy
    @order = @card.pass_purchase
    refute_equal @card.id, @order.id
    exercise("purchase_status", status: :not_found)
    sent = send_gift
    status = no_writes { exercise("purchase_status") }
    assert_equal [ sent["expires_at"], "pending" ], status.values_at("expires_at", "status")
    @card.reload.update!(activate_by: 2.hours.from_now)
    exercise("inspect", share(status), auth: @guest, status: :conflict)
    exercise("withdraw", confirm(status))
    assert_equal "revoked", exercise("purchase_status")["status"]
  end

  test "a failed registration leaves ownership, gift, and expiry unchanged" do
    preview = exercise("preview")
    reject_event("gift") { exercise("gift", confirm(preview), status: :conflict) }
    assert_nil @card.reload.gift_key
    assert_empty gifts
    sent = exercise("gift", confirm(preview))
    input = inspect_share(sent)
    reject_event("withdraw") { exercise("withdraw", confirm(sent), status: :conflict) }
    reject_event("receive") { exercise("receive", input, auth: @guest, status: :conflict) }
    assert_equal @buyer, @card.reload.holder
    assert_equal "pending", exercise("status")["status"]
    travel_to @card.gift_until + 1.second
    reject_event("gift_expired") { exercise("withdraw", confirm(sent), status: :conflict) }
    assert_equal gifts.sole.number, @card.reload.gift_key
    assert_equal %w[gift], history
  end

  test "strict JSON, hidden credentials, demo protection and no extra input" do
    previous = ENV["STARTER_DEMO_MODE"]
    url = location("preview")
    post url, params: "", headers: @auth
    assert_response :bad_request
    post url, params: "{}", headers: @auth.merge("Content-Type" => "application/json")
    assert_response :success
    post url + "?key=unwanted", params: {}, headers: @auth, as: :json
    assert_response :bad_request
    post location("gift"), params: '{"confirmation":"1","confirmation":"2"}', headers: @auth.merge("Content-Type" => "application/json")
    assert_response :bad_request
    [ { id: 11 }, { deadline: "tomorrow" }, { user: @buyer.id }, { actor: 1 }, { hours: 12 }, { token: "x" } ].each do |extra|
      exercise("preview", extra, status: :bad_request)
    end
    [ nil, "not-a-share", "a" * 1025, 1, false, [], {} ].each do |value|
      exercise("inspect", { share: value }, auth: @guest, status: :bad_request)
    end
    exercise("inspect", { share: "a" * 64 }, auth: @guest, status: :not_found)
    proof = exercise("preview")
    ENV["STARTER_DEMO_MODE"] = "true"
    exercise("gift", confirm(proof), status: :unprocessable_content)
    ENV["STARTER_DEMO_MODE"] = previous
    captures = []
    callback = ->(event) { captures << event.payload[:params].slice("share", "confirmation") }
    ActiveSupport::Notifications.subscribed(callback, "start_processing.action_controller") do
      sent = exercise("gift", confirm(proof))
      exercise("receive", inspect_share(sent), auth: @guest)
    end
    assert_equal [ { "confirmation" => "[FILTERED]" }, { "share" => "[FILTERED]" },
      { "share" => "[FILTERED]", "confirmation" => "[FILTERED]" } ], captures
  ensure
    ENV["STARTER_DEMO_MODE"] = previous
  end

  private

  def reject_event(action)
    block = ->(event) { raise Marketing::Error if event.action == action }
    MarketingEvent.set_callback(:create, :before, block)
    yield
  ensure
    MarketingEvent.skip_callback(:create, :before, block)
  end

  def issue(user, app = @program)
    binding = UserApp.create!(app: app, user: user, openid: SecureRandom.hex)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding).fetch(:token)}" }
  end

  def buy
    params = { offer: @offer, user: @buyer }
    price = Marketing::Passes.price(**params)
    order = Marketing::Passes.reserve!(**params, app: @other_app, number: BusinessNumber.generate, version: @offer.lock_version, expected: price)
    Marketing::Passes.settle!(purchase: order, outcome: "paid", cents: price["due"], paid_at: Time.current)
  end

  def gifts = @card.marketing_events.where(kind: "plan", action: "gift")
  def history = @card.marketing_events.where(action: %w[gift withdraw receive gift_expired]).order(:id).pluck(:action)
  def no_writes(&block) = assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i, &block)
  def share(sent) = { share: sent.fetch("share") }
  def confirm(result) = { confirmation: result.fetch("confirmation") }
  def send_gift = exercise("gift", confirm(exercise("preview")))
  def inspect_share(sent, auth: @guest) = share(sent).merge(confirm(exercise("inspect", share(sent), auth: auth)))
  def base_path(app = @program) = "/api/apps/wechat/#{app.appid}/"
  def location(action, id: @card.id, app: @program)
    prefix = "pass_cards/#{id}/gift"
    base_path(app) + case action
    when "gift" then prefix
    when "purchase_status" then "pass_purchases/#{@order.id}/gift/status"
    when "inspect" then "pass_gifts/preview"
    when "receive" then "pass_gifts/receive"
    when "receipt" then "pass_gifts/status"
    else "#{prefix}/#{action}"
    end
  end

  def exercise(action, input = {}, id: @card.id, auth: @auth, app: @program, status: :ok)
    post location(action, id: id, app: app), params: input, headers: auth, as: :json
    assert_response status
    return unless status == :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    body = response.parsed_body
    keys = case action
    when "preview" then %w[confirmation gift_hours id terms]
    when "purchase_status" then %w[confirmation expires_at id purchase_id share status]
    when "inspect" then %w[confirmation expires_at terms]
    when "receive", "receipt" then %w[id status]
    else %w[confirmation expires_at id share status]
    end
    assert_equal keys, body.keys.sort
    assert_equal id, body["id"] unless action == "inspect"
    assert_equal @order.id, body["purchase_id"] if action == "purchase_status"
    if body["terms"]
      assert_equal %w[activate_by activation days groups name], body["terms"].keys.sort
      assert_match(/\A[A-Za-z0-9_-]{32,1024}\z/, body["confirmation"])
    end
    if body.key?("share")
      %w[share confirmation].each do |field|
        body["status"] == "pending" ? assert_match(/\A[A-Za-z0-9_-]{32,1024}\z/, body[field]) : assert_nil(body[field])
      end
    end
    %w[user_id holder_id owner_id openid actor_id payment_no appid].each { |key| refute body.key?(key) }
    refute_includes response.body, @order.number
    refute_includes response.body, @card.gift_key if @card.reload.gift_key
    body
  end
end
