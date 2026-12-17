require "test_helper"

class MiniProgramLoginSettingsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @root = create_authorized_admin!(username: "settings_root")
    sign_in @root
  end

  test "registered WeChat apps can be assigned across mini programs and official accounts, while Douyin and conflicting Open Platforms are rejected" do
    a, b, c = %w[share_a share_b share_c].map { |appid| App.create!(provider: "wechat", appid: appid) }
    official = App.create!(provider: "wechat", app_type: "official_account", appid: "official_only")
    other = App.create!(provider: "douyin", appid: "douyin_only")
    base = { a.appid => "1", b.appid => "1", c.appid => "0", official.appid => "1" }
    revision = edit_revision(edit_admins_user_sharing_path)
    assert_select "#sidebar-menu a[href=?]", edit_admins_user_sharing_path
    assert_select "form select", count: 4
    assert_select "form select[name=?]", "sharing[memberships][#{official.appid}]", count: 1
    assert_select "form select[name=?]", "sharing[memberships][#{other.appid}]", count: 0
    save_groups(revision, base.merge(other.appid => "1"))
    assert_response :unprocessable_content
    assert_nil Setting.find_by(key: "wechat")

    save_groups(revision, base)
    assert_response :unprocessable_content
    assert_select "[role=alert]", /核实每个应用/
    assert_nil Setting.find_by(key: "wechat")
    confirm_platform!(a, b, c, official, operator: @root)
    revision = edit_revision(edit_admins_user_sharing_path)
    save_groups(revision, base)
    assert_redirected_to edit_admins_user_sharing_path
    row = Setting.find_by!(key: "wechat")
    assert_equal [ [ official.appid, a.appid, b.appid ] ], row.settings.fetch("unionid_app_groups")
    assert_audit "app.user_sharing", "success", row, "unionid_app_groups"
    save_groups(revision, base.transform_values { "0" })
    assert_response :unprocessable_content
    assert_audit "app.user_sharing", "failed", row, "unionid_app_groups"
    refute b.destroy
    refute official.destroy
    a_binding, b_binding, official_binding = [ a, b, official ].map do |app|
      UserApp.create!(app: app, user: User.create!(platform: "wechat"), openid: "known", unionid: "from-first-platform")
    end
    session = MiniProgramSession.issue!(b_binding)[:token]
    c_binding = UserApp.create!(app: c, user: User.create!(platform: "wechat"), openid: "independent", unionid: "from-unverified-platform")
    save_groups(edit_revision(edit_admins_user_sharing_path), base.merge(b.appid => "2", c.appid => "2", official.appid => "0"))
    assert_redirected_to edit_admins_user_sharing_path
    assert_equal "from-first-platform", a_binding.reload.unionid
    assert_nil b_binding.reload.unionid
    assert_nil c_binding.reload.unionid
    assert_nil official_binding.reload.unionid
    assert_equal b_binding, MiniProgramSession.new(b, session).identity
    assert_equal [ [ a.appid ], [ b.appid, c.appid ] ], row.reload.settings.fetch("unionid_app_groups")

    op1 = OpenPlatformAccount.create!(open_appid: "wxopen111111111111", name: "开放平台一", created_via_app: a, operator: @root)
    op2 = OpenPlatformAccount.create!(open_appid: "wxopen222222222222", name: "开放平台二", created_via_app: b, operator: @root)
    a.update!(open_platform_account: op1)
    official.update!(open_platform_account: op2)
    save_groups(edit_revision(edit_admins_user_sharing_path), { a.appid => "1", b.appid => "0", c.appid => "0", official.appid => "1" })
    assert_response :unprocessable_content
    assert_select "[role=alert]", /不同微信开放平台/
  end

  test "the map key is encrypted, replaceable and clearable with a field-only audit" do
    path = edit_admins_system_settings_map_path
    revision = edit_revision(path)
    first, second = SecureRandom.hex, SecureRandom.hex
    patch admins_system_settings_map_path, params: { map: { ak: first, revision: revision } }
    assert_redirected_to path
    row = Setting.find_by!(key: "baidu_map")
    assert_predicate row.settings.fetch("ak").fetch("ciphertext"), :present?
    refute_includes row.settings.to_json, first
    newer = edit_revision(path)
    assert_select "#map_ak[data-write-only]:not([value])"
    assert_not_includes response.body, first
    patch admins_system_settings_map_path, params: { map: { ak: second, revision: revision } }
    assert_response :unprocessable_content
    [ first, second ].each { |key| assert_not_includes response.body, key }
    patch admins_system_settings_map_path, params: { map: { ak: second, revision: newer } }
    assert_redirected_to path
    assert_equal second, MapSettings.new.key
    patch admins_system_settings_map_path, params: { map: { clear_key: "1", revision: MapSettings.new.revision } }
    assert_redirected_to path
    refute row.reload.settings.key?("ak")
    Log.where(action: "map_settings.update").each do |event|
      assert_equal %w[ak], event.details.fetch("fields")
      [ first, second ].each { |key| refute_includes event.details.to_json, key }
    end
  end

  test "operators and customer service cannot open, see or submit login and map settings" do
    %w[operator customer_service].each do |role|
      sign_in Admin.create!(username: role, role: role)
      get admins_root_path
      [ edit_admins_user_sharing_path, edit_admins_system_settings_map_path ].each do |path|
        assert_select "#sidebar-menu a[href=?]", path, count: 0
      end
      assert_no_difference [ "Setting.count", "Log.where(action: %w[app.user_sharing]).count" ] do
        [ edit_admins_user_sharing_path, edit_admins_system_settings_map_path ].each do |path|
          get path
          assert_response :forbidden
        end
        save_groups("ignored", { "unknown" => "1" })
        assert_response :forbidden
        patch admins_system_settings_map_path, params: { map: { ak: SecureRandom.hex } }
        assert_response :forbidden
      end
    end
  end

  private

  def edit_revision(path)
    get path
    assert_response :success
    css_select("form.card input[name$='[revision]']").to_a.sole["value"]
  end

  def save_groups(revision, memberships)
    patch admins_user_sharing_path, params: { sharing: { revision: revision, memberships: memberships } }
  end

  def assert_audit(action, status, target, *fields)
    log = Log.operations_visible_to(@root).where(action: action, status: status, actor_type: "Admin", actor_id: @root.id,
      target_type: "Setting", target_id: target.id).last!
    assert_equal fields, log.details.fetch("fields")
  end
end
