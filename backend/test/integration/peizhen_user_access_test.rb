require "test_helper"

class PeizhenUserAccessTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    travel_to Time.zone.local(2026, 12, 17, 12)
    assert_equal Admins::PeizhenUserPolicy, Admins::UserAccess.policy
    @a, @b, @c = %w[A B C].map { |name| App.create!(provider: "wechat", appid: "scope_#{name}", nickname: "入口#{name}") }
    @a_only = account("同名", [ @a ])
    @b_only = account("同名", [ @b ])
    @ab = account("双端用户", [ @a, @b ])
    @ac = account("跨组用户", [ @a, @c ])
    @c_only = account("范围之外", [ @c ])
    @ac.verify_mobile!("10012340001")
    @clerk = Admin.create!(role: "customer_service", username: "support")
    @operator = Admin.create!(role: "operator", username: "operator")
    @limited = Admin.create!(role: "super_admin", username: "limited")
    @owner = create_authorized_admin!(username: "owner")
    [ @clerk, @operator, @limited ].each { |admin| grant(admin) }
    sign_in @clerk
  end

  test "P01 one support account searches both sources, with unique rows and only authorized summaries" do
    [ [ nil, 4 ], [ @a, 3 ], [ @b, 2 ], [ nil, 4 ] ].each do |app, count|
      get admins_users_path(app_id: app&.id)
      assert_response :ok
      assert_select "tbody tr", count: count
      assert_select "td a", text: @ab.nickname, count: 1
      assert_not_includes response.body, @c.nickname
      assert_not_includes response.body, "渠道C"
    end
    assert_select "td a", text: "同名", count: 2
    assert_select "tbody tr", text: /双端用户/m do
      assert_select "td.user-source [data-list-text]", count: 2
    end
    assert_select "tbody tr", text: /跨组用户/m do
      assert_select "td.user-logins", text: "1"
      assert_select "td.user-apps", text: @a.nickname
      assert_select "td.user-login", text: /#{@ac.user_apps.for_app(@a).sole.last_sign_in_at.strftime("%m-%d")}/
    end
  end

  test "P02 user and application restrictions intersect, even for forged filters or identical appids" do
    foreign = App.create!(provider: "douyin", appid: @a.appid)
    grant(@clerk, app_ids: [ @a.id ], user_ids: [ @b_only.id, @ac.id, @c_only.id ], fields: %w[visits profile identifiers])
    get admins_users_path(app_ids: "all", user_ids: "all", fields: [ "mobile" ])
    assert_select "tbody tr", count: 1
    assert_select "td a", text: @ac.nickname
    get admins_user_path(@ac)
    assert_response :ok
    assert_select "div.fw-medium", text: "进入入口A", count: 1
    [ "渠道C", @c.nickname, "范围外设备", "OpenID", "UnionID", @ac.mobile ].each { |text| refute_includes response.body, text }
    [ admins_user_path(@a_only), admins_user_path(@b_only), admins_user_path(@ac, app_id: @c.id),
      admins_users_path(app_id: @b.id), admins_users_path(app_id: foreign.id),
      admins_users_path(app_id: [ @a.id ]), admins_users_path(app_id: "0") ].each do |path|
      get path
      assert_response :not_found
    end
    grant(@clerk, app_ids: [ @a.id, foreign.id ])
    get admins_users_path
    assert_select "tbody tr", count: 0
  end

  test "P03 missing, broken, expired and revoked grants never fall back to global data" do
    get admins_user_path(@ab)
    assert_response :ok
    setting(@clerk).destroy!
    get admins_user_path(@ab)
    assert_response :not_found
    setting(@clerk).update!(settings: {})
    get admins_users_path
    assert_select "tbody tr", count: 0
    [ { app_ids: nil }, { user_ids: [] }, { app_ids: [] }, { app_ids: [ @a.id.to_s ] },
      { user_ids: [ -1 ] }, { app_ids: [ 2**63 ] }, { role: "operator" }, { fields: [ "bad" ] },
      { sync_fans: "true" }, { app_ids: "ALL" }, { extra: 1 } ].each do |invalid|
      grant(@clerk, **invalid)
      get admins_users_path
      assert_response :ok
      assert_select "tbody tr", count: 0
      get admins_user_path(@ab)
      assert_response :not_found
    end
    grant(@clerk)
    @clerk.update!(enabled: false)
    get admins_users_path
    assert_redirected_to new_admin_session_path
    @clerk.update!(enabled: true)
    get admins_user_path(@ab)
    assert_redirected_to new_admin_session_path
  end

  test "P04 revoked fields cannot be retrieved by search, old return links or phone parameters" do
    grant(@clerk, fields: %w[mobile visits])
    get admins_user_path(@ac)
    assert_select "dd", text: "100****0001"
    assert_select "h2", text: "用户动态"
    refute_includes response.body, @ac.mobile
    get admins_users_path(q: @ac.mobile.last(4))
    assert_select "td.user-phone", text: "100****0001"
    refute_includes response.body, @ac.mobile
    grant(@clerk)
    [ admins_users_path, admins_users_path(q: @ac.user_no), admins_user_path(@ac, q: @ac.mobile),
      admins_users_path(q: @ac.mobile), admins_users_path(q: @ac.mobile.last(6)) ].each do |path|
      get path
      assert_response :ok
      [ @ac.mobile, "用户动态", "手机号", "范围外设备", "首次登录资料", "渠道C", "100****0001" ].each { |field| refute_includes response.body, field }
    end
    assert_select "table", count: 0
    get admins_users_path(q: @ac.mobile)
    assert_select "table", count: 0
    get admins_users_path(q: @ac.user_no)
    assert_select "td a", text: @ac.nickname
    grant(@owner, app_ids: "all", fields: %w[profile identifiers visits])
    sign_in @owner
    get admins_user_path(@ac)
    assert_select "dd", text: "范围外设备"
    assert_select "dd", text: @ac.user_apps.for_app(@c).sole.openid
    refute_includes response.body, @ac.mobile
  end

  test "P04 pagination and return preserve valid filters and never leak excluded identities" do
    21.times { account("分页", [ @a ]) }
    filters = { app_id: @a.id, q: "分页", status: "active", page: 2 }
    get admins_users_path(filters)
    assert_select "tbody tr", count: 1
    get css_select("tbody tr a").first["href"]
    assert_response :ok
    assert_select "a[href=?]", admins_users_path(filters), text: "返回列表"
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    refute_includes response.body, @c.nickname
  end

  test "P05 customer service dashboard omits queries and data, operator and limited super count unique users" do
    statements = []
    listener = ->(*args) { statements << args.last[:sql] }
    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { get admins_root_path }
    assert_response :ok
    assert_empty statements.grep(/FROM "users"/i)
    %w[用户总数 新增用户 近\ 7\ 天 data-admin-chart 收款记录 退款记录 导出].each { |item| refute_includes response.body, item }
    [ admins_payment_records_path, admins_refund_records_path, edit_admins_system_settings_storage_path ].each do |path|
      get path
      assert_response :forbidden
    end
    [ @operator, @limited ].each do |admin|
      sign_in admin
      get admins_root_path
      assert_select ".card-link .h1", text: "4", count: 2
      data = JSON.parse(css_select("[data-admin-chart]").first["data-admin-chart"])
      assert_equal [ 0, 0, 0, 0, 0, 0, 4 ], data.dig("series", 0, "data")
      get admins_payment_records_path
      assert_response :ok
      get edit_admins_system_settings_storage_path
      assert_response :forbidden
    end
  end

  test "P06 only global super sees other operators in history, filtering and detail" do
    other = Log.record!(category: "security", action: "admin.password", actor: @owner)
    [ @clerk, @operator, @limited, @owner ].each do |admin|
      own = Log.record!(category: "security", action: "admin.password", actor: admin)
      global = admin == @owner
      sign_in admin
      get admins_root_path
      assert_select "a[href=?]", admins_operation_log_path(own)
      assert_select "a[href=?]", admins_operation_log_path(other), count: global ? 1 : 0
      get admins_operation_logs_path(actor_id: @owner.id)
      assert_select "select[name=actor_id]", count: global ? 1 : 0
      assert_select "tbody td", text: "##{own.id}"
      assert_select "tbody td", text: "##{other.id}", count: global ? 1 : 0
      get admins_operation_log_path(other)
      assert_response(global ? :ok : :not_found)
      get admins_operation_log_path(own)
      assert_response :ok
    end
  end

  test "P06 narrowing the owner removes site menus, writes and target shortcuts but preserves personal actions" do
    sign_in @limited
    grant(@limited, app_ids: "all")
    get admins_administrators_path
    assert_response :ok
    prior = Log.record!(category: "app", action: "app.update", actor: @limited, target: @c)
    grant(@limited)
    get admins_operation_log_path(prior)
    assert_response :ok
    refute_includes response.body, "查看业务记录"
    paths = [ admins_administrators_path, admins_apps_path, admins_app_path(@a), admins_app_path(@c),
      edit_admins_system_settings_storage_path, admins_system_logs_path, admins_background_jobs_path,
      admins_notifications_path, admins_channel_qrcodes_path, edit_admins_user_sharing_path, admins_page_links_path ]
    paths.each { |path| assert_select "a[href=?]", path, count: 0 }
    paths.each do |path|
      get path
      assert_response :forbidden
    end
    assert_no_difference [ "App.count", "Admin.count", "Setting.count" ] do
      delete admins_app_path(@c)
      assert_response :forbidden
      patch admins_administrator_path(@owner), params: { administrator: { revision: @owner.managed_revision, password: "tampered" } }
      assert_response :forbidden
      assert @owner.reload.valid_password?(Admin::DEFAULT_PASSWORD)
      patch admins_system_settings_storage_path, params: { storage_settings: { service: "local" } }
      assert_response :forbidden
    end
    patch admins_account_path, params: { account: { current_password: Admin::DEFAULT_PASSWORD, password: "own-only", password_confirmation: "own-only" } }
    assert_redirected_to edit_admins_account_path
    assert @limited.reload.valid_password?("own-only")
    assert_not Admin.update_managed(@owner, { enabled: false }, actor: @owner)
    assert @owner.reload.enabled?
  end

  private

  def setting(admin)
    Setting.find_or_initialize_by(key: "admin_user_access:#{admin.id}")
  end

  def grant(admin, **overrides)
    values = { role: admin.role, app_ids: [ @a.id, @b.id ], user_ids: "all" }.merge(overrides)
    setting(admin).update!(settings: values)
  end

  def account(name, apps)
    user = User.create!(platform: "wechat", nickname: name, login_profile: { device_model: "范围外设备" })
    apps.each do |app|
      count = { @a => 1, @b => 2, @c => 9 }.fetch(app)
      binding = UserApp.create!(user: user, app: app, openid: "id-#{app.id}-#{user.id}",
        first_entry: { channel_scene: "渠道#{app.nickname.last}" }, sign_in_count: count, last_sign_in_at: (10 - count).days.ago)
      Log.record!(source: "user", category: "mini_program", action: "mini_program.entry", actor: user,
        target: binding, details: { launch_scene: "1047" })
    end
    user
  end
end
