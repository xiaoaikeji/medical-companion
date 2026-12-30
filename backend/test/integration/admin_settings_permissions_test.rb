require "test_helper"

class AdminSettingsPermissionsTest < ActionDispatch::IntegrationTest
  setup do
    @storage = Setting.create!(key: "tencent_cos", settings: { "region" => "ap-shanghai" })
    @storage.write_value("secret_key", "permission-test-only-key")
    @storage.save!
    @appearance = Setting.create!(key: "appearance", settings: { "navbar_style" => "floating" })
    @other = Admin.create!(username: "other_admin", role: "operator", appearance_overrides: { "theme_primary" => "red" })
  end

  test "super admin sees the settings menus and can edit global settings and clear storage" do
    admin = sign_in_role("super_admin")
    assert_select "header nav a[href^='/admins/system_settings']", count: 0
    access = [ edit_admins_system_settings_organization_path, edit_admins_system_settings_contact_path,
      edit_admins_system_settings_wechat_pay_path, edit_admins_system_settings_map_path,
      edit_admins_system_settings_wecom_notifications_path, edit_admins_system_settings_storage_path,
      edit_admins_system_settings_appearance_path ]
    assert_select "#sidebar-menu li.dropdown" do |groups|
      navigation = groups.to_h { |group| [ group.at_css(".dropdown-toggle").text.strip, group.css(".dropdown-item").map { |a| a["href"] } ] }
      assert_equal %w[业务管理 服务目录 财务管理 营销管理 应用管理 运营管理 系统管理], navigation.keys
      assert_equal [ admins_orders_path, admins_users_path, admins_takers_path, admins_booking_settings_path ], navigation.fetch("业务管理")
      assert_equal [ admins_services_path, admins_categories_path, admins_skills_path, admins_hospitals_path, admins_areas_path ], navigation.fetch("服务目录")
      assert_equal [ admins_payment_records_path, admins_refund_records_path, admins_commissions_path,
        admins_withdrawals_path, admins_commission_settings_path ], navigation.fetch("财务管理")
      assert_equal [ admins_point_accounts_path, admins_point_flows_path, admins_membership_levels_path, admins_membership_roster_path,
        admins_offers_path("coupon"), admins_benefits_path("coupon"), admins_offers_path("plan"), admins_benefits_path("plan"), admins_point_settings_path ], navigation.fetch("营销管理")
      assert_equal [ admins_apps_path, admins_official_account_menus_path, admins_reply_contents_path,
        admins_page_links_path, edit_admins_user_sharing_path ], navigation.fetch("应用管理")
      assert_equal [ admins_channel_qrcodes_path, admins_posters_path, admins_notifications_path, admins_group_notices_path ], navigation.fetch("运营管理")
      assert_equal [ admins_administrators_path, admins_background_jobs_path, admins_operation_logs_path,
        admins_system_logs_path, access.first ], navigation.fetch("系统管理")
    end
    assert_select "#sidebar-menu a[href=?]", admins_administrators_path, text: "后台账号"
    check_personal_appearance(admin)

    access.each do |path|
      get path
      assert_response :success
      assert_select "#sidebar-menu .dropdown.active .dropdown-toggle[aria-expanded=true] .nav-link-title", text: "系统管理"
      assert_select "#sidebar-menu [aria-current=page]", count: 1
      assert_select "#sidebar-menu .dropdown-item[aria-current=page][href=?]", access.first, text: "系统设置"
      nav_links = css_select("nav[aria-label='系统设置'] a")
      assert_equal access, nav_links.map { |link| link["href"] }
      assert_equal %w[机构资料 在线客服 微信支付 地图服务 企业微信 存储设置 后台外观], nav_links.map { |link| link.text.strip }
      assert_select "nav[aria-label='系统设置'] a.active[aria-current=page]", count: 1 do |links|
        assert_equal path, links.first["href"]
      end
      assert_select "form[data-unsaved=false]", count: 1
      assert_select "script[src*='admins/settings']", count: 1
    end
    get edit_admins_system_settings_wecom_notifications_path
    assert_select "label[for=notification_settings_webhook_key]", text: "机器人 Key"
    assert_select "#notification_settings_webhook_key[placeholder=?][aria-label=?]", "请输入企业微信群机器人 Key", "企业微信群机器人 Key"
    assert_select "button[aria-label=?][title=?]", "查看企业微信群机器人 Key说明", "可填写企业微信群机器人的 Key，也可粘贴完整的 Webhook 地址。"
    get edit_admins_system_settings_path
    assert_response :success
    assert_select "nav[aria-label='系统设置'] a.active[href=?]", edit_admins_system_settings_storage_path
    assert_no_changes -> { Admin.order(:id).pluck(:id, :appearance_overrides) } do
      patch admins_system_settings_appearance_path, params: { revision: AppearanceSettings.new.revision, appearance: { navbar_style: "default" } }
      assert_redirected_to edit_admins_system_settings_appearance_path
      assert_empty @appearance.reload.settings
      patch admins_system_settings_storage_path, params: { storage_settings: { revision: StorageSettings.new.revision, region: "ap-beijing" } }
      assert_redirected_to edit_admins_system_settings_storage_path
      assert_equal "ap-beijing", @storage.reload.settings.fetch("region")
      patch admins_system_settings_path, params: { storage_settings: { revision: StorageSettings.new.revision, clear_fields: StorageSettings::FIELDS.keys } }
      assert_redirected_to edit_admins_system_settings_storage_path
      assert_empty @storage.reload.settings
    end
  end

  %w[operator customer_service].each do |role|
    test "#{role} has only personal appearance access across current and legacy settings routes" do
      admin = sign_in_role(role)
      assert_select "#sidebar-menu a[href=?]", admins_users_path, text: "用户列表"
      assert_select "a[href^='/admins/system_settings']", count: 0
      assert_select "#sidebar-menu .dropdown-toggle", text: /应用管理|运营管理/, count: 0
      assert_select "#sidebar-menu a[href=?]", admins_notifications_path, count: 0
      assert_select "#sidebar-menu > ul > li.nav-item:not(.dropdown):last-child > a.nav-link[href=?]", admins_operation_logs_path, text: "操作日志"
      assert_select "#sidebar-menu .dropdown-toggle", text: "系统管理", count: 0
      check_personal_appearance(admin)

      assert_no_changes -> { Setting.order(:key).pluck(:key, :settings) } do
        [ edit_admins_system_settings_storage_path, edit_admins_system_settings_path, edit_admins_system_settings_appearance_path ].each do |path|
          get path
          assert_response :forbidden
          assert_not_includes response.body, "permission-test-only-key"
          assert_select "nav[aria-label='系统设置'], form[action^='/admins/system_settings']", count: 0
        end
        [ admins_system_settings_storage_path, admins_system_settings_path ].each do |path|
          revision = StorageSettings.new.revision
          patch path, params: { storage_settings: { revision: revision, region: "ap-beijing" } }
          assert_response :forbidden
          patch path, params: { storage_settings: { revision: revision, clear_fields: StorageSettings::FIELDS.keys } }
          assert_response :forbidden
        end
        patch admins_system_settings_appearance_path, params: { revision: AppearanceSettings.new.revision, appearance: { navbar_style: "default" } }
        assert_response :forbidden
      end
    end
  end

  test "an invalid storage configuration cannot preempt the global appearance permission check" do
    sign_in_role("operator")
    Setting.create!(key: "active_storage", settings: { "service" => false })
    get edit_admins_system_settings_appearance_path
    assert_response :forbidden
  end

  private

  def sign_in_role(role)
    admin = create_authorized_admin!(username: role, role: role)
    post admin_session_path, params: { admin: { username: admin.username, password: "123456" } }
    assert_redirected_to admins_root_path
    follow_redirect!
    assert_response :success
    admin
  end

  def check_personal_appearance(admin)
    assert_select "header button[aria-label='个人外观'][data-bs-target='#theme-settings']"
    assert_select "#theme-settings[data-url=?] #reset-theme-settings", admins_personal_appearance_path
    revision = css_select("#theme-settings").first["data-revision"]
    assert_no_changes -> { [ @appearance.reload.settings, @other.reload.appearance_overrides ] } do
      patch admins_personal_appearance_path, params: { admin_id: @other.id, revision: revision, appearance: { theme_primary: "purple" } }, as: :json
      assert_response :success
      assert_equal({ "theme_primary" => "purple" }, admin.reload.appearance_overrides)
      assert_equal({ "theme_primary" => "red" }, @other.reload.appearance_overrides)
      delete admins_personal_appearance_path, params: { admin_id: @other.id, revision: response.parsed_body.fetch("revision") }, as: :json
      assert_response :success
      assert_empty admin.reload.appearance_overrides
      assert_equal "floating", response.parsed_body.fetch("values").fetch("navbar_style")
    end
  end
end
