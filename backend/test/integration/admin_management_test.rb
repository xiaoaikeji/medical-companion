require "test_helper"

class AdminManagementTest < ActionDispatch::IntegrationTest
  setup do
    @root = create_authorized_admin!(username: "root")
    StorageConfiguration.reset!
  end

  test "anonymous requests require login and the username form authenticates" do
    get admins_root_path
    assert_redirected_to new_admin_session_path
    get new_admin_session_path
    assert_response :success
    post admin_session_path, params: { admin: { username: "root", password: "wrong-password" } }
    assert_response :unprocessable_content
    assert Log.where(action: "admin.sign_in", status: "failed").exists?
    login(@root)
    assert_redirected_to admins_root_path
    assert_equal "success", Log.where(action: "admin.sign_in").last.status
    get admins_root_path
    assert_response :success
  end

  test "the experience link shows the sign-in form or quietly opens the existing session" do
    get new_admin_session_path
    assert_response :success
    assert_select "form[action=?]", admin_session_path

    login(@root)
    follow_redirect!
    assert_no_difference -> { Log.where(action: "admin.sign_in").count } do
      get new_admin_session_path
      assert_redirected_to admins_root_path
      assert_nil flash[:alert]
      follow_redirect!
      assert_response :success
    end
  end

  test "submitting an old sign-in form after login has a Chinese message" do
    login(@root)
    follow_redirect!
    I18n.with_locale(:"zh-CN") do
      post admin_session_path, params: { admin: { username: @root.username, password: Admin::DEFAULT_PASSWORD } }
      assert_redirected_to admins_root_path
      assert_equal "已登录", flash[:alert]
    end
  end

  test "operators and customer service cannot reach privileged pages or writes" do
    %w[operator customer_service].each do |role|
      admin = Admin.create!(username: role, role: role)
      login(admin)
      get admins_root_path
      assert_response :success
      assert_select "a[href=?]", admins_administrators_path, count: 0
      [ admins_administrators_path, edit_admins_system_settings_storage_path ].each do |path|
        get path
        assert_response :forbidden
      end
      assert_no_difference [ "Admin.count", "Setting.count" ] do
        post admins_administrators_path, params: { administrator: { username: "escalated", role: "super_admin" } }
        assert_response :forbidden
        patch admins_system_settings_storage_path, params: { storage_settings: { service: "local" } }
        assert_response :forbidden
      end
      delete destroy_admin_session_path
    end
  end

  test "super admin creates accounts edits without clearing passwords and retains a usable super admin" do
    login(@root)
    get new_admins_administrator_path
    assert_response :success
    post admins_administrators_path, params: { administrator: { username: "helper", role: "operator", password: "" } }
    assert_redirected_to admins_administrators_path
    helper = Admin.find_by!(username: "helper")
    assert helper.valid_password?("123456")
    patch admins_administrator_path(helper), params: { administrator: { revision: helper.reload.managed_revision, name: "客服同事", role: "customer_service", password: "" } }
    assert_redirected_to admins_administrators_path
    assert helper.reload.valid_password?("123456")
    patch admins_administrator_path(@root), params: { administrator: { revision: @root.reload.managed_revision, enabled: "false" } }
    assert_response :unprocessable_content
    assert @root.reload.enabled?
  end

  test "stale account edits preserve a confirmed disable until the administrator explicitly enables it" do
    clerk = Admin.create!(username: "clerk", role: "customer_service")
    login(@root)
    get edit_admins_administrator_path(clerk)
    old = { revision: css_select("#administrator_revision").sole["value"], enabled: "true" }
    patch admins_administrator_path(clerk), params: { administrator: old.merge(enabled: "false") }
    assert_response :redirect
    patch admins_administrator_path(clerk), params: { administrator: old.merge(name: "新姓名") }
    assert_response :conflict
    assert_select ".alert-danger", text: /账号资料已变化/
    assert_select "#administrator_enabled_false[checked] + label", text: "停用"
    assert_nil clerk.reload.name
    revision = css_select("#administrator_revision").sole["value"]
    patch admins_administrator_path(clerk), params: { administrator: { revision: revision, name: "新姓名", enabled: "false" } }
    assert_response :redirect
    browser = open_session
    credentials = { admin: { username: clerk.username, password: Admin::DEFAULT_PASSWORD } }
    browser.post admin_session_path, params: credentials
    browser.get admins_root_path
    browser.assert_redirected_to new_admin_session_path

    get edit_admins_administrator_path(clerk)
    patch admins_administrator_path(clerk), params: { administrator: { revision: css_select("#administrator_revision").sole["value"], enabled: "true" } }
    assert_response :redirect
    browser.post admin_session_path, params: credentials
    browser.assert_redirected_to admins_root_path
    browser.get admins_root_path
    browser.assert_response :success
  end

  test "narrow administrator rows keep every value and edit dates follow the fields" do
    clerk = Admin.create!(username: "clerk_with_a_very_long_login_name_for_layout_checking", role: "customer_service",
      name: "欧阳夏丹青松明月清风长者关怀服务专员")
    login(@root)
    get admins_administrators_path
    assert_select "tbody tr", text: /#{clerk.username}/ do
      assert_select "td .d-sm-none", text: "姓名 #{clerk.name}"
      assert_select "td .d-sm-none .badge", "启用"
      assert_select "td .d-md-none", text: "角色 客服"
      assert_select "td .d-lg-none", text: /最近登录\s+尚未登录/
      assert_select "td .d-xl-none", text: /创建时间\s+\d{4}-/
    end
    get edit_admins_administrator_path(clerk)
    assert_select ".datagrid", 0
    assert_select ".card-body > .row ~ .border-top .admin-detail-field dt", "最近登录"
    assert_select ".card-body > .row ~ .border-top .admin-detail-field dt", "创建时间"
    get new_admins_administrator_path
    assert_select ".admin-detail-field", 0
  end

  test "administrator status and keyword filters narrow the same list" do
    matched = Admin.create!(username: "disabled_helper", role: "operator", enabled: false)
    Admin.create!(username: "enabled_helper", role: "operator")
    Admin.create!(username: "disabled_other", role: "operator", enabled: false)
    login(@root)

    get admins_administrators_path, params: { q: "helper", status: "disabled" }

    assert_response :success
    assert_select "table tbody tr", count: 1 do
      assert_select "td", text: "##{matched.id}"
    end
    assert_select "form input[name=status][value=disabled]"
  end

  test "disabling an account invalidates an already authenticated session" do
    admin = Admin.create!(username: "operator", role: "operator")
    login(admin)
    admin.update!(enabled: false)
    get admins_root_path
    assert_redirected_to new_admin_session_path
    post admin_session_path, params: { admin: { username: admin.username, password: "123456" } }
    assert_redirected_to new_admin_session_path
    assert_equal "failed", Log.where(action: "admin.sign_in").last.status
  end

  test "reactivating an account still requires fresh login on its remembered device" do
    admin = Admin.create!(username: "remembered", role: "operator")
    credentials = { admin: { username: admin.username, password: Admin::DEFAULT_PASSWORD, remember_me: "1" } }
    post admin_session_path, params: credentials
    assert_redirected_to admins_root_path
    get admins_root_path
    assert_response :success
    old_cookie = Admin.serialize_into_cookie(admin.reload)
    assert_equal admin, Admin.serialize_from_cookie(*old_cookie)

    admin.update!(enabled: false)
    admin.update!(enabled: true)
    get admins_root_path
    assert_redirected_to new_admin_session_path
    assert_nil Admin.serialize_from_cookie(*old_cookie)
    post admin_session_path, params: credentials
    assert_redirected_to admins_root_path
    get admins_root_path
    assert_response :success
  end

  test "own password change requires the old password and cannot change role" do
    admin = Admin.create!(username: "operator", role: "operator")
    login(admin)
    get edit_admins_account_path
    assert_select ".account-password .settings-row input[type=password]", count: 3
    assert_select ".account-password .settings-row" do |rows|
      assert_equal %w[当前密码 新密码 确认新密码], rows.map { |row| row.at_css("label").text.strip }
      assert rows.all? { |row| row.css("input[type=password]").size == 1 }
    end
    patch admins_account_path, params: { account: { current_password: "wrong-password", password: "new-password", password_confirmation: "new-password" } }
    assert_response :unprocessable_content
    assert admin.reload.valid_password?("123456")
    failure = Log.find_by!(action: "admin.password", status: "failed", actor_id: admin.id)
    assert_equal({ "reason" => "账号校验失败" }, failure.details)
    assert_not_includes failure.attributes.to_json, "new-password"
    assert_not_includes failure.attributes.to_json, "wrong-password"
    patch admins_account_path, params: { account: { current_password: "123456", password: "new-password", password_confirmation: "new-password", role: "super_admin" } }
    assert_redirected_to edit_admins_account_path
    assert admin.reload.valid_password?("new-password")
    assert_equal "operator", admin.role
    get admins_root_path
    assert_response :success
  end

  test "super admin password reset invalidates an older session" do
    admin = Admin.create!(username: "operator", role: "operator")
    login(admin)
    assert Admin.update_managed(admin, { password: "reset-password" }, actor: @root)
    get admins_root_path
    assert_redirected_to new_admin_session_path
  end

  test "storage shows status and blanks all rejected public fields without echoing credentials" do
    login(@root)
    patch admins_system_settings_path, params: { storage_settings: { revision: StorageSettings.new.revision, service: "local", secret_id: "fake-secret-id", secret_key: "fake-secret-key", region: "ap-shanghai", bucket: "test-bucket-123" } }
    assert_redirected_to edit_admins_system_settings_storage_path
    get edit_admins_system_settings_storage_path
    assert_response :success
    assert_select "#storage_settings_secret_key[type=text][data-write-only][autocomplete=off]:not([value])"
    assert_select "label[for=storage_settings_secret_key] ~ [data-credential-status]", text: "已配置"
    assert_not_includes response.body, "fake-secret-key"
    assert_not_includes response.body, "fake-secret-id"
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    invalid = {
      region: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=region-fixture-only",
      bucket: "https://bucket-fixture-only:demo@storage.example.invalid",
      endpoint: "https://storage.example.invalid/?key=endpoint-fixture-only"
    }
    patch admins_system_settings_storage_path, params: { storage_settings: invalid.merge(revision: StorageSettings.new.revision,
      secret_key: "another-test-secret") }
    assert_response :unprocessable_content
    assert_select "#sidebar-menu a[aria-current=page][href=?]", edit_admins_system_settings_organization_path, text: "系统设置"
    assert_select "nav[aria-label=系统设置] a.active[href=?]", edit_admins_system_settings_storage_path
    assert_not_includes response.body, "another-test-secret"
    assert_not_includes response.body, "fake-secret-key"
    invalid.each_key do |field|
      assert_not_includes response.body, "#{field}-fixture-only"
      assert_select "#storage_settings_#{field}.is-invalid:not([value])"
    end
    assert_select "#storage_settings_secret_key[type=text][data-write-only][autocomplete=off]:not([value])"
    assert_equal "fake-secret-key", Setting.read_integration_value(:tencent_cos, :secret_key)
    failure = Log.find_by!(action: "storage_settings.update", status: "failed", actor_id: @root.id)
    assert_equal({ "fields" => %w[secret_key region bucket endpoint], "reason" => "配置校验失败" }, failure.details)
    get admins_operation_logs_path
    assert_response :success
    get admins_operation_log_path(failure)
    assert_response :success
    assert_not_includes response.body, "fake-secret-key"
    assert_not_includes response.body, "another-test-secret"
    assert_not_includes response.body, "endpoint-fixture-only"
  end

  test "storage rejects known robot paths and keeps even formerly public addresses write-only" do
    reader = create_authorized_admin!(username: "storage_reader")
    legacy = Setting.create!(key: "tencent_cos")
    legacy.update_columns(settings: {
      "region" => "https://example.invalid/?key=legacy-region-fixture",
      "bucket" => { "value" => "legacy-bucket-fixture" },
      "endpoint" => "https://hooks.slack.com/services/demo-workspace/demo-channel/legacy-endpoint-fixture"
    })
    login(reader)
    get edit_admins_system_settings_storage_path
    assert_response :success
    %w[region bucket endpoint].each do |field|
      assert_select "#storage_settings_#{field}:not([value])"
      assert_not_includes response.body, "legacy-#{field}-fixture"
    end

    endpoint = "https://storage.example.invalid/services/preview/channel/cos-api"
    patch admins_system_settings_storage_path, params: { storage_settings: { revision: StorageSettings.new.revision,
      service: "tencent_cos", secret_id: "fixture-cos-id", secret_key: "fixture-cos-key",
      region: "ap-shanghai", bucket: "fixture-bucket-123", endpoint: " #{endpoint} " } }
    assert_redirected_to edit_admins_system_settings_storage_path
    assert_not_includes legacy.reload.settings.fetch("endpoint").to_json, endpoint
    assert_equal endpoint, Setting.read_integration_value(:tencent_cos, :endpoint)
    digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "tencent_cos.endpoint:#{endpoint}")
    legacy.update!(settings: legacy.settings.merge("endpoint_public_digest" => digest))
    follow_redirect!
    assert_select "details:not([open]) #storage_settings_endpoint[data-write-only]:not([value])"
    assert_select "#storage_settings_endpoint_visibility", count: 0
    assert_not_includes response.body, endpoint
    assert_select "#storage_settings_region[value='ap-shanghai']"
    assert_select "#storage_settings_bucket[value='fixture-bucket-123']"

    webhook = "https://hooks.slack.com/services/demo-workspace/demo-channel/rejected-endpoint-fixture"
    patch admins_system_settings_storage_path, params: { storage_settings: {
      revision: StorageSettings.new.revision, endpoint: webhook } }
    assert_response :unprocessable_content
    assert_select "#storage_settings_endpoint.is-invalid:not([value])"
    assert_select "details[open] #endpoint-error", text: "须为有效的 HTTPS API 地址"
    assert_not_includes response.body, "rejected-endpoint-fixture"
    assert_equal endpoint, Setting.read_integration_value(:tencent_cos, :endpoint)
    assert_equal({ "fields" => [ "endpoint" ], "reason" => "配置校验失败" }, Log.last.details)
  end

  test "legacy custom endpoints stay usable and private across updates and SQL logging" do
    previous = "https://automation.example.invalid/hooks/legacy-private-fixture"
    replacement = "https://storage.example.invalid/s3/new-private-fixture"
    legacy = Setting.create!(key: "tencent_cos")
    legacy.update_columns(settings: { "endpoint" => previous })
    reader = create_authorized_admin!(username: "private_endpoint_reader")
    login(@root)
    buffer = StringIO.new
    logger = ActiveSupport::Logger.new(buffer)
    Rails.logger.broadcast_to(logger)

    get edit_admins_system_settings_path
    assert_response :success
    assert_select "#storage_settings_endpoint[data-write-only]:not([value])"
    assert_not_includes response.body, previous
    patch admins_system_settings_path, params: { storage_settings: {
      revision: StorageSettings.new.revision, bucket: "fixture-bucket-123", endpoint: "" } }
    assert_redirected_to edit_admins_system_settings_storage_path
    assert_equal previous, Setting.read_integration_value(:tencent_cos, :endpoint)

    patch admins_system_settings_storage_path, params: { storage_settings: {
      revision: StorageSettings.new.revision, endpoint: replacement, region: "invalid region" } }
    assert_response :unprocessable_content
    assert_select "#storage_settings_endpoint[data-write-only]:not([value])"
    [ previous, replacement ].each { |value| assert_not_includes response.body, value }
    assert_equal previous, Setting.read_integration_value(:tencent_cos, :endpoint)

    patch admins_system_settings_storage_path, params: { storage_settings: { revision: StorageSettings.new.revision, endpoint: replacement } }
    assert_redirected_to edit_admins_system_settings_storage_path
    assert_equal replacement, Setting.read_integration_value(:tencent_cos, :endpoint)
    assert_predicate legacy.reload.settings.dig("endpoint", "ciphertext"), :present?
    assert_match(/Setting Update.*\[FILTERED\]/, buffer.string)
    [ previous, replacement ].each { |value| assert_not_includes buffer.string, value }

    open_session do |other|
      other.post admin_session_path, params: { admin: { username: reader.username, password: "123456" } }
      other.get edit_admins_system_settings_storage_path
      other.assert_response :success
      other.assert_select "#storage_settings_endpoint[data-write-only]:not([value])"
      other.assert_select "label[for=storage_settings_endpoint] ~ [data-credential-status]", text: "已配置"
      other.assert_not_includes other.response.body, replacement
    end
  ensure
    Rails.logger.stop_broadcasting_to(logger) if logger
  end

  test "malformed storage submissions retain their bad request status and a redacted audit" do
    login(@root)
    patch admins_system_settings_storage_path, params: { storage_settings: "bad-test-secret" }
    assert_response :bad_request
    failure = Log.find_by!(action: "storage_settings.update", actor_id: @root.id, status: "failed")
    assert_equal({ "fields" => [], "reason" => "配置校验失败" }, failure.details)
  end

  test "invalid configured services block storage use but can be repaired from the settings page" do
    login(@root)
    record = Setting.create!(key: "active_storage")
    [ false, 0, "unknown-test-service" ].each do |invalid|
      record.update!(settings: { "service" => invalid })
      get admins_root_path
      assert_response :service_unavailable
      get edit_admins_system_settings_storage_path
      assert_response :success
      assert_select "[data-storage-service] option[selected][disabled][value='']", text: /存储方式无效/
      assert_select "[data-storage-service] option[value=local][selected]", count: 0
      assert_not_includes response.body, "unknown-test-service"
    end
    patch admins_system_settings_storage_path, params: { storage_settings: { revision: StorageSettings.new.revision, service: "local" } }
    assert_redirected_to edit_admins_system_settings_storage_path
    get admins_root_path
    assert_response :success
  end

  test "client refresh failure reports a committed save and retries on the next request" do
    login(@root)
    config = Rails.application.config.active_storage
    old_registry = ActiveStorage::Blob.services
    original = config.service_configurations
    config.service_configurations = { "test-only-private-detail" => {} }
    patch admins_system_settings_storage_path, params: { storage_settings: { revision: StorageSettings.new.revision, secret_key: "saved-test-secret" } }
    assert_redirected_to edit_admins_system_settings_storage_path
    follow_redirect!
    assert_response :success
    assert_includes response.body, "配置已保存，存储客户端刷新失败"
    assert_not_includes response.body, "test-only-private-detail"
    assert_select "#storage_settings_secret_key[type=text][data-write-only][autocomplete=off]:not([value])"
    assert_not_includes response.body, "saved-test-secret"
    assert_equal "saved-test-secret", Setting.read_integration_value(:tencent_cos, :secret_key)
    saved = Log.find_by!(action: "storage_settings.update", actor_id: @root.id)
    failure = Log.find_by!(action: "storage_settings.refresh", status: "failed", request_id: saved.request_id)
    assert_equal "success", saved.status
    assert_equal({ "reason" => "配置已保存，存储客户端刷新失败" }, failure.details)
    assert_same old_registry, ActiveStorage::Blob.services
    config.service_configurations = original
    get admins_root_path
    assert_response :success
    assert_not_same old_registry, ActiveStorage::Blob.services
  ensure
    config.service_configurations = original if config
    StorageConfiguration.reset!
  end

  test "saving the storage form keeps inherited COS values out of the database" do
    external = {
      "ACTIVE_STORAGE_SERVICE" => "tencent_cos",
      "TENCENT_COS_SECRET_ID" => "test-only-env-id",
      "TENCENT_COS_SECRET_KEY" => nil,
      "TENCENT_COS_REGION" => "ap-shanghai",
      "TENCENT_COS_BUCKET" => "env-bucket-123",
      "TENCENT_COS_ENDPOINT" => nil
    }
    previous = external.keys.to_h { |key| [ key, ENV[key] ] }
    credentials = Rails.application.credentials
    had_cos = credentials.keys.include?(:tencent_cos)
    previous_cos = credentials[:tencent_cos]
    credentials[:tencent_cos] = { secret_key: "test-only-credentials-key" }
    ENV.update(external)

    login(@root)
    get edit_admins_system_settings_storage_path
    assert_response :success
    values = { "revision" => css_select("input[name='storage_settings[revision]']").first["value"],
      "service" => css_select("[data-storage-service] option[selected]").first["value"] }
    %w[secret_id secret_key].each do |field|
      assert_select "[data-storage-provider=tencent_cos]:not([hidden]) input#storage_settings_#{field}[type=text][data-write-only][autocomplete=off]:not([value])"
      assert_select "label[for=storage_settings_#{field}] ~ [data-credential-status]", text: "已配置"
      values[field] = ""
    end
    assert_not_includes response.body, "test-only-env-id"
    assert_not_includes response.body, "test-only-credentials-key"
    {
      "region" => [ "ap-shanghai", "ENV" ], "bucket" => [ "env-bucket-123", "ENV" ]
    }.each do |field, (expected, source)|
      input = css_select("[data-storage-provider=tencent_cos]:not([hidden]) input[type=text][name='storage_settings[#{field}]']").first
      assert_equal expected, input["value"]
      assert_select "label[for=storage_settings_#{field}] ~ [data-configuration-source]", text: source, count: 1
      values[field] = input["value"]
    end
    assert_select "#storage_settings_endpoint[data-write-only]:not([value])"
    assert_equal "https://cos.ap-shanghai.myqcloud.com", StorageSettings.new.read("endpoint")
    patch admins_system_settings_storage_path, params: { storage_settings: values }
    assert_redirected_to edit_admins_system_settings_storage_path
    assert_empty Setting.find_by!(key: "tencent_cos").settings
    assert_empty Log.last.details.fetch("fields")

    patch admins_system_settings_storage_path, params: { storage_settings: values.merge("secret_key" => "updated-test-only-key", "secret_id" => "") }
    assert_redirected_to edit_admins_system_settings_storage_path
    assert_nil Setting.read_integration_value(:active_storage, :service)
    assert_nil Setting.read_integration_value(:tencent_cos, :bucket)
    assert_equal "updated-test-only-key", Setting.read_integration_value(:tencent_cos, :secret_key)
    assert_equal [ "secret_key" ], Log.last.details.fetch("fields")
    patch admins_system_settings_storage_path, params: { storage_settings: { revision: StorageSettings.new.revision, clear_fields: [ "secret_key" ] } }
    follow_redirect!
    assert_select "#storage_settings_secret_key[type=text][data-write-only][autocomplete=off]:not([value])"
    assert_select "label[for=storage_settings_secret_key] ~ [data-credential-status]", text: "已配置"
    assert_not_includes response.body, "test-only-credentials-key"
    assert_equal "test-only-credentials-key", StorageSettings.new.read("secret_key")
    assert_empty Setting.find_by!(key: "tencent_cos").settings
  ensure
    ENV.update(previous)
    if had_cos
      credentials[:tencent_cos] = previous_cos
    else
      credentials.delete(:tencent_cos)
    end
    StorageConfiguration.reset!
  end

  private

  def login(admin)
    post admin_session_path, params: { admin: { username: admin.username, password: "123456" } }
  end
end
