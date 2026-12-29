require "test_helper"

class AdminUsersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  # The original Starter contract includes raw verified phones and all apps.
  # PeizhenUserAccessTest exercises the installed, narrower project policy.
  teardown { Admins::UserAccess.policy = @project_policy }

  setup do
    @project_policy = Admins::UserAccess.policy
    Admins::UserAccess.policy = Admins::UserAccess::DEFAULT_POLICY
    @reader = Admin.create!(username: "user_reader", role: "customer_service")
    sign_in @reader
    @a = App.create!(provider: "wechat", appid: "fixture_store", nickname: "门店小程序")
    @b = App.create!(provider: "wechat", appid: "fixture_branch", nickname: "分店小程序")
    @official = App.create!(provider: "wechat", app_type: "official_account", appid: "fixture_news", nickname: "服务公众号")
    @user = User.create!(platform: "wechat", nickname: "小王", mobile: "10000000001", mobile_verified_at: 1.day.ago,
      last_login_at: Time.current, login_profile: { first_ip: "192.0.2.1", device_model: "测试手机", operating_system: "系统 1",
        region: { country: "中国", province: "广东省", city: "深圳市" } })
    @a_identity = UserApp.create!(user: @user, app: @a, openid: "fixture-a-openid", unionid: "fixture-union",
      sign_in_count: 2, last_sign_in_at: 1.day.ago, first_entry: { launch_scene: 1047, channel_scene: "门店大厅" })
    UserApp.create!(user: @user, app: @b, openid: "fixture-b-openid", sign_in_count: 1, last_sign_in_at: Time.current,
      first_entry: { launch_scene: 1007, channel_scene: "分店入口" })
    @follower = User.create!(platform: "wechat", nickname: "仅关注用户", status: "disabled")
    followed = UserApp.create!(user: @follower, app: @official, openid: "fixture-follower")
    OfficialAccountFan.create!(user_app: followed, subscribed: true, observed_at: Time.current)
  end

  test "expired user and activity pages return a valid page without losing context" do
    get admins_users_path(page: 93, q: @user.nickname, status: "active")
    assert_response :ok
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "[data-user-list] a[href=?]", admins_user_path(@user, status: "active", q: @user.nickname)
    assert_select "input[name=q][placeholder=?]", "昵称/手机/编号"

    Log.record!(source: "user", category: "mini_program", action: "mini_program.entry", actor: @user, target: @a_identity)
    get admins_user_path(@user, page: 2, history_page: 99)
    assert_response :ok
    assert_select "a[href=?]", admins_user_patients_path(@user, back: { page: 2 })
    assert_select "main .list-group-item", text: /进入门店小程序/
    assert_select "main", text: /暂无用户动态/, count: 0
  end

  test "official account rows keep their follow status on compact screens" do
    get admins_users_path(app_id: @official.id)
    assert_select "td.user-follow-status.d-none.d-sm-table-cell", text: "已关注"
    assert_select "td .d-sm-none", text: "已关注"
  end

  test "one row per account, distinct official account users, and combined search and app filters" do
    other_app = App.create!(provider: "douyin", appid: @a.appid)
    other = User.create!(platform: "douyin", mobile: "10000000002")
    UserApp.create!(app: other_app, user: other, openid: "other-platform")

    get admins_users_path
    assert_response :success
    assert_select "[data-user-list] tbody tr", count: 3
    assert_select "nav[aria-label='使用应用'] a[aria-current='page']", text: "全部"
    assert_select "nav[aria-label='使用应用'] a[href=?]", admins_users_path(app_id: @a.id), text: @a.nickname
    assert_select "form[role='search'] select", count: 0
    refute_match(/\d+\s*位用户/, css_select("form[role='search']").text)
    assert_select "td a", text: "抖音用户#{other.id}"
    assert_select "td a", text: other.user_no, count: 0
    assert_select "h1", text: "用户列表"
    assert_select "header a[href=?]", admins_users_path, text: "用户列表"
    assert_select "th", text: "用户"
    assert_select "tr", text: /小王.*10000000001.*门店小程序、分店小程序/m, count: 1
    assert_select "td.user-logins", text: "3"
    assert_select "td.user-region", text: "广东省 · 深圳市"
    assert_select "td.user-source", text: /门店小程序 · 扫描小程序码 · 门店大厅.*分店小程序 · 单聊分享 · 分店入口/
    assert_select "tr", text: /仅关注用户.*服务公众号.*已停用.*尚未登录/m, count: 1
    assert_select "td.user-apps small, td.user-apps .text-secondary", count: 0
    refute_includes response.body, other.mobile

    [ @user.user_no, "小王", @user.verified_mobile ].each do |query|
      get admins_users_path, params: { q: query, app_id: @a.id, status: "active" }
      assert_response :success
      assert_select "[data-user-list] tbody tr", count: 1
      assert_select "td a", text: "小王"
    end
    get admins_users_path, params: { app_id: @b.id }
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "td a", text: "小王"
    assert_select "nav[aria-label='使用应用'] a[aria-current='page']", text: @b.nickname
    assert_select "form[role='search'] input[type=hidden][name=app_id][value=?]", @b.id.to_s
    get admins_users_path, params: { app_id: @official.id, status: "disabled" }
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "td a", text: @follower.nickname
    get admins_users_path, params: { q: other.mobile }
    assert_select "[data-user-list] table", count: 0
    assert_select ".empty-title", "没有找到匹配的用户"
  end

  test "switching the application keeps the other filters, distinguishes duplicate names, and resets the page" do
    @b.update!(nickname: @a.nickname)
    filters = { q: "小王", status: "active" }
    get admins_users_path, params: filters.merge(app_id: @a.id)
    assert_select "nav[aria-label='使用应用'] a[aria-current='page']", text: "#{@a.nickname} · 微信小程序 · #{@a.appid}"
    assert_select "nav[aria-label='使用应用'] a[href=?]", admins_users_path(filters.merge(app_id: @b.id)), text: "#{@b.nickname} · 微信小程序 · #{@b.appid}"
    assert_select "nav[aria-label='使用应用'] a[href=?]", admins_users_path(filters), text: "全部"
    assert_select "form[role='search'] input[type=hidden][name=status][value=active]"
  end

  test "details keep each app's first entry and reveal only the identity fields available to the current role" do
    filters = { app_id: @b.id, status: "active", q: "小王" }
    get admins_user_path(@user, filters)
    assert_select "h1", text: "用户详情"
    assert_response :success
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_select "a[href=?]", admins_users_path(filters), text: "返回列表"
    [ "10000000001", "中国 · 广东省 · 深圳市", "测试手机", "系统 1" ].each { |field| assert_select "dd", text: field }
    assert_select "div.list-group-item", text: /门店小程序.*fixture_store.*1047.*门店大厅/m, count: 1
    assert_select "div.list-group-item", text: /分店小程序.*fixture_branch.*1007.*分店入口/m, count: 1
    [ @a_identity.openid, @a_identity.unionid, "192.0.2.1", "sessions" ].each { |field| refute_includes response.body, field }

    sign_in Admin.create!(username: "users_root", role: "super_admin")
    get admins_user_path(@user)
    assert_response :success
    assert_select "dd", text: @a_identity.openid
    assert_select "dd", text: @a_identity.unionid
    refute_includes response.body, "192.0.2.1"
  end

  test "user history checks actor and binding ownership and hides historic free text" do
    private_detail = "private-historic-fixture"
    @a.update!(nickname: nil)
    Log.record!(source: "user", category: "mini_program", action: "mini_program.entry", actor: @user,
      target: @a_identity, details: { launch_scene: "1047", channel_scene: private_detail })
    Log.record!(source: "user", category: "mini_program", action: "mini_program.entry", actor: @user,
      target: @follower.user_apps.first, details: { launch_scene: 1005 })
    get admins_user_path(@user)
    assert_response :ok
    assert_select ".list-group-item", /进入#{@a.appid}.*扫描小程序码/m
    assert_not_includes response.body, private_detail
    assert_not_includes response.body, "微信首页搜索"
  end

  test "pagination preserves filters and exposes each account on exactly one page" do
    users = 21.times.map { User.create!(platform: "wechat", nickname: "同批用户") }
    filters = { q: "同批用户", status: "active" }
    get admins_users_path, params: filters
    assert_response :success
    assert_select "[data-user-list] tbody tr", count: 20
    assert_select "nav[aria-label='列表分页'] a[href=?]", admins_users_path(filters.merge(page: 2)), text: "下一页"
    assert_select "td a[href=?]", admins_user_path(users.first, filters), count: 0
    get admins_users_path, params: filters.merge(page: 2)
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "td a[href=?]", admins_user_path(users.first, filters.merge(page: 2)), text: "同批用户"
    assert_select "td a[href=?]", admins_user_path(users.first, filters.merge(page: 2)), text: "查看"
  end

  test "list, search and details use the same platform name and avatar without changing the stored nickname" do
    @user.update!(nickname: nil, avatar_url: "https://example.invalid/user.jpg")
    label = "微信用户#{@user.id}"
    get admins_users_path(q: label)
    assert_response :success
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "td a", text: label
    assert_select "td .avatar", text: "微"
    assert_select "td img[src=?]", @user.avatar_url
    refute_includes css_select("tbody").text, @user.user_no
    get admins_user_path(@user)
    assert_select "h2", text: label
    assert_select "img[src=?]", @user.avatar_url
    assert_select "dd", text: @user.user_no
    assert_nil @user.reload.nickname
    @user.update!(nickname: "已选昵称")
    get admins_users_path(q: label)
    assert_select "[data-user-list] tbody tr", count: 0
  end

  test "user queries require an enabled admin and no user write route is available" do
    sign_out @reader
    [ admins_users_path, admins_user_path(@user) ].each do |path|
      get path
      assert_redirected_to new_admin_session_path
    end
    @reader.update!(enabled: false)
    sign_in @reader
    get admins_user_path(@user)
    assert_redirected_to new_admin_session_path
    sign_in Admin.create!(username: "user_operator", role: "operator")
    get admins_user_path(@user)
    assert_response :success
    assert_select "dd", text: @user.verified_mobile
    refute_includes response.body, @a_identity.openid
    assert_no_changes -> { @user.reload.status } do
      patch admins_user_path(@user), params: { user: { status: "disabled" } }
      assert_response :not_found
    end
  end

  test "combined mini program and official account user shows once in all, matches both filters, and separates follow status from account status" do
    qrcode = OfficialAccountQrcode.create!(app: @official, name: "门店大厅海报", scene: "qd_HallPoster01", url: "https://example.invalid/qr", ticket: "t1")
    oa_identity = UserApp.create!(user: @user, app: @official, openid: "fixture-user-oa-openid", unionid: "fixture-union")
    OfficialAccountFan.create!(user_app: oa_identity, subscribed: true, subscribed_at: 2.days.ago, observed_at: Time.current, qr_scene: qrcode.scene)
    @follower.user_apps.first.official_account_fan.update!(subscribed: false, subscribed_at: 5.days.ago, unsubscribed_at: 1.day.ago, qr_scene: qrcode.scene)

    get admins_users_path
    assert_response :success
    assert_select "[data-user-list] tbody tr", count: 2
    assert_select "tr", text: /小王.*门店小程序、分店小程序、服务公众号/m, count: 1

    get admins_users_path(app_id: @a.id)
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "td a", text: "小王"
    assert_select "nav[aria-label='关注状态']", count: 0

    get admins_users_path(app_id: @official.id)
    assert_response :success
    assert_select "[data-user-list] tbody tr", count: 2
    assert_select "nav[aria-label='关注状态']"
    assert_select "tr", text: /小王.*已关注.*门店大厅海报.*是.*正常/m, count: 1
    assert_select "tr", text: /仅关注用户.*已取消关注.*门店大厅海报.*否.*已停用/m, count: 1

    get admins_users_path(app_id: @official.id, follow_status: "subscribed", status: "active")
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "td a", text: "小王"

    get admins_users_path(app_id: @official.id, follow_status: "unsubscribed", status: "disabled")
    assert_select "[data-user-list] tbody tr", count: 1
    assert_select "td a", text: "仅关注用户"

    get admins_user_path(@user, app_id: @official.id, follow_status: "subscribed")
    assert_response :success
    assert_select "div.list-group-item", text: /服务公众号.*已关注.*门店大厅海报.*是/m, count: 1
    refute_includes response.body, oa_identity.openid
  end
end
