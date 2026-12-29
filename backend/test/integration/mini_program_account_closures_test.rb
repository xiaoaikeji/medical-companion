require "test_helper"
require_relative "../support/mini_program_account_lifecycle"

class MiniProgramAccountClosuresTest < ActionDispatch::IntegrationTest
  include MiniProgramAccountLifecycle

  test "fresh explicit confirmation closes once, retires every device and cannot be reversed by ordinary edits" do
    another = auth(@identity)
    other_app = App.create!(provider: "wechat", appid: "exit_other", status: "active")
    sibling = UserApp.create!(app: other_app, user: @account, openid: SecureRandom.hex)
    old = auth(sibling)
    @account.update!(login_profile: { subscriptions: { @identity.id => { "news" => { active: true, grants: [ "grant" ], remaining: 1 } } } })
    request_body = decision(intent)
    assert_empty @exchanges
    result = confirm_exit(request_body)
    assert_equal %w[cancelled_at number status], result.keys.sort
    assert_equal "cancelled", result["status"]
    assert_equal "cancelled", @account.reload.status
    assert_equal 1, @account.session_version
    assert_equal [ "cancellation_request" ], @account.login_profile.keys
    assert AccountClosure.find_by!(user: @account).matches?(@account)
    assert_equal %w[exit_app], @exchanges
    [ @identity, sibling ].each do |binding|
      assert_empty binding.reload.sessions
      assert_empty binding.role_sessions
    end
    [ [ @auth, @entry ], [ another, @entry ], [ old, other_app ] ].each do |headers, app|
      get staff_path("me", app), headers: headers
      assert_response :unauthorized
    end
    confirm_exit(request_body, status: :unauthorized)
    assert_raises(ActiveRecord::RecordInvalid) { @account.update!(status: "active") }
    assert_raises(MiniProgramSession::Expired) { token_for(@identity) }
    assert_equal 1, AccountClosure.where(user: @account).count
    assert_equal 1, @exchanges.size
  end

  test "explicit surrender closes only these free coupons and debits every original point batch" do
    first = coupon
    second = coupon(future: true)
    grant(32)
    grant(58)
    view = intent
    assert_equal "confirm", view["next_step"]
    assert view["requires_waiver"]
    input = decision(view)
    confirm_exit(input.merge(waive_free_benefits: false), status: :conflict)
    confirm_exit(input.merge(points: 0), status: :conflict)
    confirm_exit(input.merge(coupon_ids: [ first.id ]), status: :conflict)
    post staff_path("account/cancellation/preview", @entry), headers: @auth, as: :json, params: {}
    confirm_exit(input.merge(confirmation: response.parsed_body.fetch("confirmation")), status: :conflict)
    assert_empty @exchanges
    confirm_exit(input)
    receipt = AccountClosure.find_by!(user: @account)
    assert_equal [ first.id, second.id ], receipt.coupon_ids
    assert_equal [ "closed", "closed" ], [ first.reload.state, second.reload.state ]
    assert_equal 90, receipt.points
    assert_equal 0, Points::Book.read(@account.reload).available
    assert_equal 0, Points::AccountPage.read([ @account.id ]).fetch(@account.id).fetch("balance")
    assert_equal [ -58, -32 ], PointEntry.where(user: @account, kind: "waive").pluck(:points).sort
    assert_raises(Points::Denied) { grant(1) }
  end

  test "withdrawn session, changed assets and new unresolved applications during exchange cannot commit" do
    grant(12)
    input = decision(intent)
    @exchange = -> { grant(8) }
    confirm_exit(input, status: :conflict)
    assert_equal 20, @account.reload.points
    input = decision(intent)
    @exchange = -> { progress!("pending") }
    confirm_exit(input, status: :conflict)
    assert_equal "progress", intent["next_step"]
    assert_equal "pending", confirm_exit(input, status: :accepted)["request_status"]
    progress!("review")
    assert_equal "review", confirm_exit(input, status: :accepted)["request_status"]
    assert_equal 2, @exchanges.size
    progress!("rejected")
    @exchange = -> { MiniProgramSession.new(@entry, @auth["Authorization"].delete_prefix("Bearer ")).revoke! }
    confirm_exit(decision(intent), status: :unauthorized)
    assert_equal 20, @account.reload.points
    assert_equal "active", @account.status
    refute AccountClosure.exists?(user: @account)
  end

  test "no phone, session, profile permission, cached code, different identity or application can stand in for this proof" do
    @identity.update!(unionid: "trusted_one")
    input = decision(intent)
    [ :code, :confirmation, :confirm_both_roles, :waive_free_benefits, :coupon_ids, :points ].each do |key|
      confirm_exit(input.except(key), status: :bad_request)
    end
    [ { code: " " }, { confirm_both_roles: 1 }, { confirm_both_roles: false }, { points: 0.5 }, { proof: true },
      { user_id: @account.id }, { role: "staff" }, { mobile: "123" }, { ticket: "patient" } ].each do |change|
      confirm_exit(input.merge(change), status: :bad_request)
    end
    confirm_exit(input, status: :conflict, headers: @auth.except("X-Role-Version"))
    confirm_exit(input, status: :unauthorized, headers: {})
    confirm_exit(input, status: :conflict, headers: auth(@identity))
    assert_empty @exchanges
    @unionid = "trusted_two"
    confirm_exit(input, status: :forbidden)
    @unionid = "trusted_one"
    @openid = "someone_else"
    confirm_exit(input, status: :forbidden)
    @invalid = true
    confirm_exit(input, status: :unprocessable_content)
    assert_equal "active", @account.reload.status
    refute AccountClosure.exists?(user: @account)
  end

  test "an application change or a different role session invalidates an already displayed decision" do
    peer = App.create!(provider: "wechat", appid: "exit_extra", status: "active", appsecret: SecureRandom.hex)
    second = UserApp.create!(app: peer, user: @account, openid: SecureRandom.hex)
    headers = auth(second)
    input = decision(intent)
    confirm_exit(input, app: peer, headers: headers, status: :conflict)
    confirm_exit(input, app: peer, status: :unauthorized)
    assert_empty @exchanges
    @exchange = -> { @entry.update!(appsecret: SecureRandom.hex) }
    confirm_exit(input, status: :service_unavailable)
    @exchange = -> { @entry.update!(status: "disabled") }
    confirm_exit(decision(intent), status: :forbidden)
    assert_equal "active", @account.reload.status
    assert_not_empty @identity.reload.sessions
    assert_not_empty second.reload.sessions
    assert_empty AccountClosure.all
  end

  test "neither a duplicated key nor an unexpected query can select an authority" do
    input = decision(intent)
    path = staff_path("account/cancellation/confirm", @entry)
    headers = @auth.merge("Content-Type" => "application/json")
    post path, headers: headers, params: input.to_json.sub("{", '{"confirm_both_roles":false,')
    assert_response :bad_request
    post path + "?proof=yes", headers: headers, params: input.to_json
    assert_response :bad_request
    post path, headers: @auth, params: input
    assert_response :bad_request
    assert_empty @exchanges
    assert_equal "active", @account.reload.status
  end

  test "linked dossiers, unexplained metadata and failed delivery evidence cannot be silently removed" do
    @account.update!(login_profile: { subscriptions: { unknown: [] } })
    assert_equal "support", intent["next_step"]
    @account.update!(login_profile: { foreign: "private" })
    assert_equal "support", intent["next_step"]
    @account.update!(login_profile: {})
    data = { target: { channel_type: "wecom_group" }, messages: [ { id: "body", type: "text", content: { text: "fixture" } } ] }
    notice = Notification.create!(subject: @account, event: "phone_authorized", status: "sending", payload: data)
    assert_equal "support", intent["next_step"]
    notice.update!(status: "sent")
    assert_equal "confirm", intent["next_step"]
    patient = Patient.create!(user: @account, name: "测试档案")
    view = intent
    assert_equal "support", view["next_step"]
    assert_nil view["confirmation"]
    assert patient.reload.persisted?
    assert_empty @exchanges
    refute AccountClosure.exists?(user: @account)
  end

  test "real buyer and staff assignments on both sides keep the original order and both accounts" do
    prepare_staff
    staff_booking
    buyer_headers = auth(UserApp.for_app(@apps.first).find_by!(user: @buyer))
    original = @row.reload.attributes
    [ [ @apps.first, buyer_headers, "buyer_orders" ], [ @program, @headers, "staff_orders" ] ].each do |app, headers, issue|
      view = intent(app: app, headers: headers)
      assert_equal "resolve", view["next_step"]
      assert_includes view["check"]["issues"].pluck("code"), issue
      assert_nil view["confirmation"]
    end
    assert_equal original, @row.reload.attributes
    assert_empty @exchanges
  end

  test "an aborted receipt rolls back coupons, points, status and sessions together" do
    item = coupon
    grant(36)
    input = decision(intent)
    before = [ @identity.reload.sessions, @account.reload.attributes, item.attributes ]
    trap_log = ->(event) do
      raise ActiveRecord::RecordInvalid if event.payload[:sql].include?('INSERT INTO "logs"')
    end
    ActiveSupport::Notifications.subscribed(trap_log, "sql.active_record") do
      confirm_exit(input, status: :conflict)
    end
    assert_equal before, [ @identity.reload.sessions, @account.reload.attributes, item.reload.attributes ]
    refute AccountClosure.exists?(user: @account)
    refute PointOperation.exists?(user: @account, kind: "waive")
  end

  test "cancelled subscriptions and a pending notice never become grants for another platform" do
    other = User.create!(platform: "douyin", nickname: "样本")
    other.verify_mobile!("10000000001")
    @account.verify_mobile!("10000000001")
    @account.update!(login_profile: { subscriptions: { @identity.id => { "task" => { active: false, remaining: 2,
      grants: [ "issued" ] } } } })
    data = { target: { channel_type: "wecom_group" }, messages: [ { id: "body", type: "text", content: { text: "fixture" } } ] }
    notice = Notification.create!(subject: @account, event: "phone_authorized", status: "pending", payload: data)
    state = other.reload.attributes
    confirm_exit(decision(intent))
    assert_not @account.reload.login_profile.key?("subscriptions")
    assert_not @account.notification_deliverable?("phone_authorized")
    Notifications::Delivery.run(notice.id)
    assert notice.reload.disabled?
    assert_nil notice.sent_at
    assert_equal state, other.reload.attributes
    assert_raises(Memberships::Denied) { Memberships::Account.write(@account) { flunk } }
  end

  test "no completion while a purchase or free entitlement is still reserved" do
    input = decision(intent)
    offer = MarketingOffer.create!(name: "原次卡", kind: "plan", enabled: true, terms: {})
    purchase = PassPurchase.create!(user: @account, app: @entry, marketing_offer: offer, state: "reserved",
      number: SecureRandom.hex, snapshot: { name: "原次卡" })
    assert_includes intent["check"]["issues"].pluck("code"), "purchase_pending"
    confirm_exit(input, status: :conflict)
    assert_equal "reserved", purchase.reload.state
    purchase.update!(state: "closed")
    grant(56)
    before = decision(intent)
    ledger = Points::Ledger.new(@account)
    hold = ledger.hold!(key: "reserved", source: "service", number: "reserved", amount: 30, deadline: 10.minutes.from_now)
    confirm_exit(before, status: :conflict)
    ledger.settle!(key: "release", hold: hold, outcome: :closed)
    confirm_exit(before, status: :conflict)
    assert_empty @exchanges
    confirm_exit(decision(intent))
    assert_equal 0, @account.reload.points
  end
end
