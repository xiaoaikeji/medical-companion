require "test_helper"

class AdminUserAccessTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @original = Admins::UserAccess.policy
    @admin = Admin.create!(username: "scoped_reader", role: "customer_service")
    sign_in @admin
    @a = App.create!(provider: "wechat", appid: "scope_a", nickname: "可见应用")
    @b = App.create!(provider: "wechat", appid: "scope_b", nickname: "隐藏应用")
    @account = App.create!(provider: "wechat", appid: "scope_oa", app_type: "official_account", nickname: "隐藏公众号")
    @shared = User.create!(platform: "wechat", nickname: "共享用户", mobile: "10000000003", mobile_verified_at: 1.day.ago,
      login_profile: { device_model: "隐藏设备", region: { city: "隐藏地区" } }, last_login_at: Time.current)
    @other = User.create!(platform: "wechat", nickname: "隐藏用户")
    @first = UserApp.create!(user: @shared, app: @a, openid: "visible-open", sign_in_count: 2, last_sign_in_at: 2.days.ago)
    second = UserApp.create!(user: @shared, app: @b, openid: "hidden-open", sign_in_count: 11,
      last_sign_in_at: Time.current, first_entry: { channel_scene: "隐藏入口" })
    UserApp.create!(user: @other, app: @b, openid: "other-open")
    follower = UserApp.create!(user: @shared, app: @account, openid: "fan-open")
    @fan = OfficialAccountFan.create!(user_app: follower, subscribed: true, observed_at: Time.current)
    [ @first, second ].each do |identity|
      Log.record!(source: "user", category: "mini_program", action: "mini_program.entry", actor: @shared,
        target: identity, details: { launch_scene: "1047" })
    end
    @grant = { app_ids: [ @a.id ], user_ids: :all, fields: %i[visits profile identifiers], sync_fans: true }
    Admins::UserAccess.policy = ->(actor) { @grant if actor.id == @admin.id }
  end

  teardown { Admins::UserAccess.policy = @original }

  test "scope precedes filtering, phone lookup, summaries and visits, even with identical appids" do
    same = App.create!(provider: "douyin", appid: @a.appid)
    UserApp.create!(user: User.create!(platform: "douyin", nickname: "同号外部"), app: same, openid: "other-provider")
    get admins_users_path
    assert_response :ok
    assert_select "tbody tr", count: 1
    assert_select "td.user-logins", text: "2"
    assert_select "td.user-apps", text: @a.nickname
    assert_select "input[placeholder='昵称 / 用户编号']"
    [ "隐藏", "同号外部", @shared.mobile ].each { |text| refute_includes response.body, text }
    [ @shared.mobile, @other.nickname, @other.user_no ].each do |query|
      get admins_users_path(q: query)
      assert_response :ok
      assert_select "tbody tr", count: 0
    end
    get admins_user_path(@shared, app_id: @a.id)
    assert_response :ok
    assert_select "div.fw-medium", text: "进入可见应用", count: 1
    [ "隐藏", @shared.mobile, @first.openid, "hidden-open", "首次登录资料" ].each { |text| refute_includes response.body, text }
    @grant[:fields] = [ :mobile ]
    get admins_users_path(q: @shared.mobile)
    assert_select "td.user-phone", text: @shared.mobile
    get admins_user_path(@shared)
    assert_select "dd", text: @shared.mobile
    refute_includes response.body, "用户动态"
  end

  test "direct IDs, stale permissions and old fan links cannot expand the grant" do
    get admins_users_path
    assert_response :ok
    [ admins_user_path(@other), admins_user_path(@shared, app_id: @b.id), admins_users_path(app_id: @b.id),
      admins_users_path(app_id: "#{@a.id}x"), admins_official_account_fans_path(app_id: [ @account.id ]),
      admins_official_account_fans_path(app_id: @account.id),
      admins_app_fan_path(@account, @fan) ].each do |path|
      get path
      assert_response :not_found
    end
    @grant[:app_ids] = [ @account.id ]
    get admins_app_fan_path(@account, @fan)
    assert_redirected_to admins_user_path(@shared, app_id: @account.id)
    follow_redirect!
    assert_response :ok
    assert_select "dd", text: "否"
    refute_includes response.body, @a.nickname
    get admins_users_path(app_id: @account.id, follow_status: "subscribed")
    assert_select "td.user-mini-program", text: "否"
    post sync_admins_app_fans_path(@account)
    assert_response :forbidden
    @grant[:user_ids] = [ @other.id ]
    get admins_app_fan_path(@account, @fan)
    assert_response :not_found
    get admins_user_path(@shared)
    assert_response :not_found
    get admins_users_path
    assert_select "tbody tr", count: 0
  end

  test "empty and malformed grants fail closed on the dashboard and user directory" do
    get admins_root_path
    assert_response :ok
    assert_select "[data-dashboard=support]"
    assert_select "[data-admin-chart]", count: 0
    [ nil, {}, { app_ids: [], user_ids: :all }, { app_ids: :all, user_ids: [] },
      { app_ids: [ @a.id, nil ], user_ids: :all }, { app_ids: :all, user_ids: nil } ].each do |grant|
      @grant = grant
      get admins_users_path
      assert_response :ok
      assert_select "tbody tr", count: 0
      get admins_root_path
      assert_select "[data-dashboard], [data-task], [data-admin-chart]", count: 0
      assert_select "nav[aria-label=快捷导航] a[href=?]", admins_orders_path, count: 0
      get admins_user_path(@shared)
      assert_response :not_found
    end
  end

  test "scoped admin dashboard omits logs and direct paths still restrict access" do
    @admin.update!(role: "super_admin")
    sign_in @admin
    root = Admin.create!(username: "scoped_other", role: "super_admin")
    own = Log.record!(category: "security", action: "admin.password", actor: @admin)
    other = Log.record!(category: "security", action: "admin.password", actor: root)
    get admins_root_path
    assert_select "a[href=?]", admins_operation_log_path(own), count: 0
    assert_select "a[href=?]", admins_operation_log_path(other), count: 0
    get admins_operation_logs_path(actor_id: root.id)
    assert_response :ok
    assert_select "select[name=actor_id]", count: 0
    assert_select "tbody td", text: "##{own.id}"
    assert_select "tbody td", text: "##{other.id}", count: 0
    get admins_operation_log_path(other)
    assert_response :not_found
    get admins_operation_log_path(own)
    assert_response :ok
  end

  test "super role cannot bypass a narrowed user grant or run a stale queued sync" do
    @admin.update!(role: "super_admin")
    sign_in @admin
    @grant[:fields] = []
    get admins_user_path(@shared)
    assert_response :ok
    refute_includes response.body, @first.openid
    get admins_root_path
    assert_select "[data-dashboard=operations]"
    assert_select "[data-admin-chart], [aria-label=平台概况]", count: 0
    assert_no_difference("OfficialAccountFanSync.count") do
      post sync_admins_app_fans_path(@account)
      assert_response :forbidden
      @grant[:app_ids] = [ @account.id ]
      get admins_users_path(app_id: @account.id)
      assert_response :ok
      assert_select "#fan-sync, #fan-sync-form", count: 0
      post sync_admins_app_fans_path(@account)
      assert_response :forbidden
      @grant[:user_ids] = [ @shared.id ]
      post sync_admins_app_fans_path(@account)
      assert_response :forbidden
    end
    run = OfficialAccountFanSync.create!(app: @account, operator: @admin)
    WechatPlatform::FanSyncWorker.new.perform(run.id)
    assert_equal "failed", run.reload.state
    assert_match(/无权/, run.error)
    assert @fan.reload.subscribed?
  end
end
