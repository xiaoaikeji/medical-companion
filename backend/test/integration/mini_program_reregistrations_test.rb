require "test_helper"
require_relative "../support/mini_program_account_lifecycle"

class MiniProgramReregistrationsTest < ActionDispatch::IntegrationTest
  include MiniProgramAccountLifecycle

  test "login stops on closure and two new proofs for the same intent yield one new owner without old history" do
    @identity.update!(sign_in_count: 17, last_sign_in_at: 1.day.ago)
    @account.update!(nickname: "旧用户", mobile: "10000000001", mobile_verified_at: Time.current)
    MiniProgramVisit.record(@identity, { launch_scene: 1001, entry_id: "previous_entry" }, ip: nil)
    late = UserApp.find(@identity.id)
    old_id = @identity.id
    grant(80)
    coupon
    confirm_exit(decision(intent))
    assert_no_difference([ "User.count", "AccountHandover.count", "Coupon.count" ]) do
      2.times { assert_equal "registration_required", challenge.fetch("code") }
    end
    assert_empty @identity.reload.sessions
    input = application(challenge)
    created = register(input)
    new_owner = @identity.reload.user
    refute_equal @account.id, new_owner.id
    assert_equal old_id, @identity.id
    assert_equal [ @account.id ], AccountHandover.ancestors_of(new_owner.id)
    assert_equal "cancelled", @account.reload.status
    assert_empty @account.user_apps
    assert_not @account.destroy
    assert_equal 1, @identity.sign_in_count
    assert_empty @identity.first_entry
    assert_empty @identity.role_sessions
    assert_equal 1, @identity.sessions.size
    assert_equal [ nil, nil, nil, 0, {} ], new_owner.attributes.values_at("mobile", "nickname", "avatar_url", "points", "login_profile")
    assert_equal Memberships::Account::BASIC, Memberships::Account.read(new_owner).current
    assert_empty Coupon.where(user: new_owner)
    assert_equal new_owner.user_no, created["user_no"]
    get staff_path("me", @entry), headers: @auth
    assert_response :unauthorized
    get staff_path("me", @entry), headers: headers_for(created.dig("session", "token"))
    assert_response :ok
    assert_equal new_owner.user_no, response.parsed_body["user_no"]
    assert_not MiniProgramVisit.record(late, { launch_scene: 1002 }, ip: nil)
    assert_empty @identity.reload.first_entry
    assert_equal [ @account.id ], Log.where(target_type: "UserApp", target_id: @identity.id, action: "mini_program.entry").pluck(:actor_id)
    assert_raises(MiniProgramSession::Expired) { token_for(late) }
    assert_no_difference([ "User.count", "AccountHandover.count", "Coupon.count" ]) do
      replay = register(input.merge(code: SecureRandom.hex), status: :ok)
      assert_equal created.except("session"), replay.except("session")
      assert_nil replay["session"]
      assert_equal 1, @identity.reload.sessions.size
    end
    assert_equal new_owner.user_no, login(status: :created).fetch("user_no")
    assert_equal "active", new_owner.reload.status
  end

  test "a second generation keeps welcome redemptions scoped to the original event and protects plan quotas" do
    category = Category.create!(kind: "service", name: "陪诊")
    Service.create!(name: "陪诊服务", category: category, enabled: true, price: 6000, duration: 60,
      rules: { no_skill_required: true, requires_presence: true })
    first = welcome
    PeizhenCoupons.welcome(@account, @entry)
    assert_equal first.id, Coupon.where(user: @account).sole.marketing_offer_id
    plan = MarketingOffer.create!(name: "示例次卡", kind: "plan", enabled: true, per_user: 1, terms: {})
    purchase = PassPurchase.create!(user: @account, app: @entry, marketing_offer: plan, state: "retired",
      number: SecureRandom.hex, snapshot: { name: "原方案" })
    second = welcome
    2.times do
      confirm_exit(decision(intent))
      register(application(challenge))
      @account = @identity.reload.user
      @auth = auth(@identity)
      assert_raises(Marketing::Error) { plan.check_capacity!(@account) }
      assert_raises(Marketing::Denied) do
        Marketing::Coupons.issue!(user: @account, offer: first, app: @entry, source: "newcomer",
          number: "welcome.#{first.id}.#{@account.id}")
      end
    end
    assert_equal [ first.id, second.id ], Coupon.where(source: "newcomer").order(:id).pluck(:marketing_offer_id)
    assert_equal 2, AccountHandover.ancestors_of(@account.id).size
    purchase.update!(state: "refunded")
    plan.check_capacity!(@account)
  end

  test "explicit registration requires fresh matching proof, no existing login and the original intent" do
    confirm_exit(decision(intent))
    input = application(challenge)
    original = @identity.reload.attributes
    count = @exchanges.size
    [ { confirm_new_account: false }, { code: nil }, { role: "user" }, { user_id: @account.id },
      { confirmation: "z" * 64 }, { openid: @openid } ].each do |change|
      register(input.merge(change), status: :bad_request)
    end
    register(input, headers: @auth, status: :bad_request)
    assert_equal count, @exchanges.size
    register(input.merge(confirmation: "a" * 64), status: :conflict)
    @openid = "different"
    register(input, status: :conflict)
    @openid = @identity.openid
    @invalid = true
    register(input, status: :unprocessable_content)
    assert_equal original, @identity.reload.attributes
    assert_empty AccountHandover.all
  end

  test "ambiguous visitors, missing ownership and post-closure evidence prevent handover" do
    confirm_exit(decision(intent))
    input = application(challenge)
    scope = { category: "mini_program", action: "mini_program.entry", source: "user", target: @identity }
    Log.record!(**scope)
    register(input, status: :conflict)
    assert_equal "identity_conflict", login["code"]
    assert_equal @account.id, @identity.reload.user_id
    assert_empty @identity.sessions
    assert_empty AccountHandover.all
  end

  test "the original trusted group can hand each binding to a single successor" do
    setup_group
    confirm_exit(decision(intent))
    assert_difference("User.count", 1) do
      first = register(application(challenge))
      @openid = @sibling.openid
      second = register(application(challenge(@peer)), app: @peer)
      assert_equal first["user_no"], second["user_no"]
      refute_equal first.dig("session", "token"), second.dig("session", "token")
      get staff_path("me", @peer), headers: headers_for(first.dig("session", "token"))
      assert_response :unauthorized
    end
    assert_equal @identity.reload.user_id, @sibling.reload.user_id
    assert_equal 2, AccountHandover.where(from_user: @account).count
  end

  test "invalid sharing settings and a first visit without matching facts cannot authorize transfer" do
    MiniProgramVisit.record(@identity, { launch_scene: 1001, entry_id: "original" }, ip: nil)
    confirm_exit(decision(intent))
    input = application(challenge)
    config = Setting.create!(key: "wechat", settings: { unionid_app_groups: [ [ @entry.appid ], [ @entry.appid ] ] })
    assert_equal "identity_conflict", login["code"]
    register(input, status: :conflict)
    config.update!(settings: { unionid_app_groups: [] })
    @identity.reload.update!(first_entry: { launch_scene: 1002 })
    register(input, status: :conflict)
    assert_equal @account.id, @identity.reload.user_id
    assert_empty AccountHandover.all
  end

  test "a verified successor gets neither the old worker subscription nor the old pending notification" do
    @identity.update!(unionid: "original_identity")
    @unionid = "original_identity"
    @account.update!(login_profile: { subscriptions: { @identity.id => {
      "invitation" => { active: true, remaining: 3, grants: [ "once" ] }
    } } })
    template = { target: { channel_type: "wecom_group" }, messages: [ { id: "body", type: "text", content: { text: "fixture" } } ] }
    job = Notification.create!(subject: @account, event: "phone_authorized", status: "pending", payload: template)
    confirm_exit(decision(intent))
    register(application(challenge))
    successor = @identity.reload.user
    assert_nil @account.reload.login_profile["subscriptions"]
    assert_nil successor.login_profile["subscriptions"]
    assert_equal @account.id, job.reload.subject_id
    Notifications::Delivery.run(job.id)
    assert job.reload.disabled?
    assert_nil job.sent_at
    @unionid = "different_identity"
    assert_equal "identity_conflict", login.fetch("code")
    assert_equal "original_identity", @identity.reload.unionid
    assert_equal 1, @identity.sessions.size
  end

  test "an original grant cannot become a newcomer grant by changing channels on registration" do
    category = Category.create!(kind: "service", name: "测试服务")
    Service.create!(name: "试验", category: category, enabled: true, price: 5000, duration: 60,
      rules: { no_skill_required: true, requires_presence: true })
    offer = welcome
    offer.update!(terms: offer.terms.merge("channels" => %w[newcomer claim]))
    issued = Marketing::Coupons.issue!(user: @account, app: @entry, source: "claim", offer: offer, number: SecureRandom.hex)
    confirm_exit(decision(intent))
    register(application(challenge))
    assert_equal "closed", issued.reload.state
    assert_equal 1, offer.coupons.count
    assert_empty Coupon.where(user: @identity.reload.user)
    login(status: :created)
    assert_equal 1, offer.coupons.count
  end

  test "an unrelated candidate or missing UnionID cannot merge an old account" do
    setup_group
    confirm_exit(decision(intent))
    input = application(challenge)
    @unionid = nil
    register(input, status: :conflict)
    @unionid = "same_union"
    @sibling.update!(unionid: "other")
    other = User.create!(platform: "wechat")
    UserApp.create!(app: @peer, user: other, unionid: @unionid, openid: SecureRandom.hex)
    register(input, status: :conflict)
    assert_equal "identity_conflict", login["code"]
    refute AccountHandover.exists?
    assert_equal @account.id, @identity.reload.user_id
  end

  test "a registration failure after moving the identity rolls back creation, session and handover" do
    confirm_exit(decision(intent))
    input = application(challenge)
    before = @identity.reload.attributes
    hook = ->(event) { raise ActiveRecord::RecordInvalid if event.payload[:sql].include?('INSERT INTO "logs"') }
    assert_no_difference([ "User.count", "AccountHandover.count" ]) do
      ActiveSupport::Notifications.subscribed(hook, "sql.active_record") { register(input, status: :conflict) }
    end
    assert_equal before, @identity.reload.attributes
    assert_equal "cancelled", @account.reload.status
  end

  test "the same phone on another platform never authorizes or joins this verified WeChat transfer" do
    @account.verify_mobile!("10000000001")
    other = User.create!(platform: "douyin")
    other.verify_mobile!("10000000001")
    original = other.reload.attributes
    confirm_exit(decision(intent))
    result = register(application(challenge))
    refute_includes [ @account.user_no, other.user_no ], result.fetch("user_no")
    assert_equal original, other.reload.attributes
    assert_nil @identity.reload.user.verified_mobile
    assert_not_includes AccountHandover.ancestors_of(@identity.user_id), other.id
  end

  test "an official account candidate or a group change cannot take a closed identity" do
    @peer = App.create!(provider: "wechat", app_type: "official_account", appid: "exit_official", status: "active")
    confirm_platform!(@entry, @peer)
    @unionid = "trusted_union"
    @identity.update!(unionid: @unionid)
    confirm_exit(decision(intent))
    input = application(challenge)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ [ @entry.appid, @peer.appid ] ] })
    register(input, status: :conflict)
    fan = UserApp.create!(app: @peer, user: User.create!(platform: "wechat"), openid: SecureRandom.hex, unionid: @unionid)
    old = fan.attributes
    assert_equal "identity_conflict", login.fetch("code")
    assert_equal old, fan.reload.attributes
    assert_equal @account.id, @identity.reload.user_id
    refute AccountHandover.exists?
  end

  test "manually changing status or adding debt after closure does not issue a fresh login" do
    assert_raises(ActiveRecord::RecordInvalid) { @account.update!(status: "cancelled") }
    @account.reload
    confirm_exit(decision(intent))
    input = application(challenge)
    User.where(id: @account.id).update_all(frozen_balance: 1)
    register(input, status: :conflict)
    assert_equal "identity_conflict", login["code"]
    assert_empty @identity.reload.sessions
    assert_equal 1, @account.reload.frozen_balance
    refute AccountHandover.exists?
  end

  private

  def setup_group
    @peer = App.create!(provider: "wechat", appid: "exit_peer", status: "active", appsecret: SecureRandom.hex)
    confirm_platform!(@entry, @peer)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ [ @entry.appid, @peer.appid ] ] })
    @unionid = "same_union"
    @identity.update!(unionid: @unionid)
    @sibling = UserApp.create!(app: @peer, user: @account, openid: SecureRandom.hex, unionid: @unionid)
  end

  def welcome
    MarketingOffer.create!(kind: "coupon", name: "演示新人礼", enabled: true, terms: { channels: [ "newcomer" ],
      discount: 100, minimum: 2000, scope: "all", points: false, days: 7 })
  end

  def login(app = @entry, status: :conflict)
    exercise("session", { code: SecureRandom.hex }, headers: {}, app: app, status: status)
  end

  def challenge(app = @entry)
    login(app).tap do |result|
      assert_equal "registration_required", result["code"]
      assert_match(/\A[0-9a-f]{64}\z/, result["confirmation"])
      assert_equal %w[code confirmation message], result.keys.sort
    end
  end

  def application(result)
    { confirmation: result.fetch("confirmation"), code: SecureRandom.hex, confirm_new_account: true }
  end

  def register(input, status: :created, app: @entry, headers: {})
    exercise("account/reregistration", input, status: status, headers: headers, app: app)
  end
end
