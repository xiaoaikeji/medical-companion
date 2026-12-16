require "test_helper"

class AppHistoryTest < ActiveSupport::TestCase
  test "empty applications can be deleted without retired management tables" do
    tables = ApplicationRecord.connection.tables
    assert_empty tables & %w[mini_program_releases mini_program_audits location_interface_applications
      wechat_violations wechat_appeals wechat_category_acceptances wechat_link_operations open_platform_operations]
    %w[wechat douyin].each do |provider|
      app = App.create!(provider: provider, appid: "empty_app")
      assert app.destroy
      assert_not App.exists?(app.id)
    end
  end

  test "a historical notification still prevents application deletion" do
    app = App.create!(provider: "wechat", appid: "protected_app")
    event = app.wechat_notification_events.create!(event_key: "historic", kind: "passed", message: "历史", status: "pending")
    assert_not app.destroy
    assert App.exists?(app.id)
    assert_not event.notification_deliverable?
  end

  test "shared accounts, open platform creators and plugins independently protect deletion" do
    admin = Admin.create!(username: "history", role: "super_admin")
    creator, linked, shared, plugin = %w[creator linked shared plugin].map do |id|
      App.create!(provider: "wechat", appid: id)
    end
    account = OpenPlatformAccount.create!(open_appid: "example_open", name: "服务号组", operator: admin, created_via_app: creator)
    linked.update!(open_platform_account: account)
    Setting.create!(key: "wechat", settings: { MiniProgramLoginSettings::FIELD => [ [ shared.appid, "other" ] ] })
    WechatPluginUpdate.create!(app: plugin, plugin_appid: "example_plugin", version: "1.0.0")
    [ creator, linked, shared, plugin ].each do |app|
      assert_not app.destroy
      assert App.exists?(app.id)
    end
  end
end
