require "test_helper"
require_relative "../support/wechat_http_test"

class StarterDemoTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include WechatHttpTest

  setup do
    @previous_mode = ENV["STARTER_DEMO_MODE"]
    ENV["STARTER_DEMO_MODE"] = "1"
    install_wechat_stubs
    sign_in Admin.create!(username: "demo_operator", role: "super_admin")
  end

  teardown do
    ENV["STARTER_DEMO_MODE"] = @previous_mode
    remove_wechat_stubs
  end

  test "authenticated uploads and configuration writes stop before storage, jobs or WeChat" do
    official = App.create!(provider: "wechat", app_type: "official_account", appid: "fixture_official")
    app = App.create!(provider: "wechat", appid: "fixture_demo", status: "active")
    user = User.create!(platform: "wechat")
    identity = user.user_apps.create!(app: app, openid: "fixture_demo_member")
    token = MiniProgramSession.issue!(identity).fetch(:token)
    headers = { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }
    objects = -> { Dir.glob(File.join(ActiveStorage::Blob.service.root, "**", "*")).select { |path| File.file?(path) }.sort }
    before_objects = objects.call
    assert_no_difference([ "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count", "Setting.count", "OfficialAccountMenu.count" ]) do
      Sidekiq.testing!(:fake) do
        assert_no_difference -> { Sidekiq::Job.jobs.size } do
          post media_admins_app_reply_contents_path(official), params: { file: upload }, headers: headers
          assert_blocked
          post media_admins_app_official_account_menu_path(official), params: { file: upload, kind: "image" }, headers: headers
          assert_blocked
          patch api_mini_program_me_path(app.appid), params: { nickname: "另一个昵称", avatar: upload }, headers: headers
          assert_response :unprocessable_content
          assert_equal StarterDemo::MESSAGE, response.parsed_body.fetch("message")
          assert_not_equal "另一个昵称", user.reload.nickname
          post publish_admins_app_official_account_menu_path(official), as: :json
          assert_blocked
          post sync_admins_app_fans_path(official), as: :json
          assert_blocked
          post api_mini_program_entry_scenes_path(app.appid), headers: headers, as: :json
          assert_response :no_content
        end
      end
    end
    assert_equal before_objects, objects.call
  end

  test "failed notifications and stored payment credentials survive direct submissions" do
    Sidekiq.testing!(:fake) do
      account = App.create!(provider: "wechat", appid: "fixture_notify")
      notification = Notification.create!(event: "activity_start", subject: account, status: "failed",
        payload: { target: { channel_type: "wecom_group" }, messages: [ { id: "first", type: "text", content: { text: "示例" } } ] },
        response_data: { messages: [ { message_id: "first", status: "failed" } ] })
      initial = notification.attributes
      assert_no_difference -> { Sidekiq::Job.jobs.size } do
        post retry_failed_admins_notification_path(notification), params: { message_ids: [ "first" ] }, as: :json
        assert_blocked
      end
      assert_equal initial, notification.reload.attributes
    end

    saved = Setting.create!(key: "wechat_pay", settings: { v3_api_key: { ciphertext: ActiveRecord::Encryption.encryptor.encrypt("fixture-secret") } })
    original = saved.settings
    [ { clear_settings: "1" }, { v3_api_key: "replacement-fixture" } ].each do |change|
      patch admins_system_settings_wechat_pay_path, params: { wechat_pay: change.merge(revision: WechatPaySettings.new.revision) }, as: :json
      assert_blocked
      assert_equal original, saved.reload.settings
    end
  end

  test "plugin browsing leaves version confirmation pending and allows reading existing WeChat material" do
    app = configure_account(App.create!(provider: "wechat", appid: "fixture_plugins"))
    op = WechatPluginUpdate.create!(app: app, plugin_appid: "wxTool", version: "1.2")
    @stubs.post("/wxa/plugin") { response_for(plugin_list: [ { appid: op.plugin_appid, nickname: "插件", version: op.version, status: 2 } ]) }
    get admins_app_path(app, tab: "plugins")
    assert_response :ok
    assert_select "table", text: /wxTool/
    refute op.reload.confirmed?

    official = configure_account(App.create!(provider: "wechat", app_type: "official_account", appid: "fixture_material"))
    @stubs.post("/cgi-bin/freepublish/batchget") { response_for(total_count: 1, item: [ { article_id: "fixture", content: { news_item: [ { title: "门店指南" } ] } } ]) }
    get articles_admins_app_official_account_menu_path(official)
    assert_response :ok
    assert_equal "门店指南", response.parsed_body.fetch("items").sole.fetch("label")
  end

  test "poster preview reuses existing codes but cannot generate a new limited code" do
    app = configure_account(App.create!(provider: "wechat", appid: "fixture_poster"))
    target = { target_kind: "mini_program", app_id: app.id, page_path: "pages/index/index" }
    calls = 0
    @stubs.post("/wxa/getwxacode") do
      calls += 1
      [ 200, { "Content-Type" => "image/png" }, file_fixture("storage.png").binread ]
    end
    ENV["STARTER_DEMO_MODE"] = "0"
    post admins_poster_code_path, params: { target: target }, as: :json
    assert_response :success
    existing = response.parsed_body.fetch("image")
    ENV["STARTER_DEMO_MODE"] = "1"
    post admins_poster_code_path, params: { target: target }, as: :json
    assert_response :success
    assert_equal existing, response.parsed_body.fetch("image")
    post admins_poster_code_path, params: { target: target.merge(page_query: "visit=2") }, as: :json
    assert_blocked
    assert_equal 1, calls
  end

  test "server rejects a direct contact save and still enforces role permissions" do
    assert_no_difference("Setting.count") do
      patch admins_system_settings_contact_path, as: :json
      assert_blocked
    end
    sign_in Admin.create!(username: "demo_reader", role: "customer_service")
    patch admins_system_settings_contact_path, as: :json
    assert_response :forbidden
  end

  private

  def upload = fixture_file_upload("storage.png", "image/png")

  def assert_blocked
    assert_response :unprocessable_content
    assert_equal StarterDemo::MESSAGE, response.parsed_body.fetch("error")
  end
end
