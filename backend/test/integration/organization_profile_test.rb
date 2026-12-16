require "test_helper"

class OrganizationProfileTest < ActionDispatch::IntegrationTest
  test "organization settings publish only the organization profile and log changed fields" do
    admin = Admin.create!(username: "organization_admin", role: "super_admin")
    post admin_session_path, params: { admin: { username: admin.username, password: Admin::DEFAULT_PASSWORD } }
    assert_redirected_to admins_root_path
    get edit_admins_system_settings_organization_path
    assert_response :success
    assert_select "input[name='organization[address]']"
    assert_select "#organization_show_phone_on_homepage:not([checked])"

    record = Setting.create!(key: "organization", settings: { "unrelated_key" => "internal-only-value" })
    app = App.create!(provider: "wechat", app_type: "mini_program", appid: "wxorganizationdemo", nickname: "示例服务小程序", status: "active")
    config_path = api_app_configuration_path(app.provider, app.appid)
    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision, company_name: "示例机构",
      address: "办公楼一号入口", mobile: "010-00000000", time_range: "周一至周六 08:00–17:30",
      introduction: "关于我们", announcement: "门店通知\r\n请提前签到",
      show_phone_on_homepage: "1", image: fixture_file_upload("storage.png", "image/png") } }
    assert_redirected_to edit_admins_system_settings_organization_path
    follow_redirect!
    assert_response :success
    assert_select "input[name='organization[remove_image]']"

    get config_path
    assert_response :success
    assert_equal "示例服务小程序", response.parsed_body.fetch("nickname")
    profile = response.parsed_body.fetch("organization")
    assert_equal "示例机构", profile.fetch("company_name")
    assert_equal "办公楼一号入口", profile.fetch("address")
    assert_equal "010-00000000", profile.fetch("mobile")
    assert_equal "周一至周六 08:00–17:30", profile.fetch("time_range")
    assert_equal "关于我们", profile.fetch("introduction")
    assert_equal "门店通知\n请提前签到", profile.fetch("announcement")
    assert_equal true, profile.fetch("show_phone_on_homepage")
    assert_not_includes response.body, "internal-only-value"
    assert_equal "internal-only-value", record.reload.settings.fetch("unrelated_key")
    image_path = URI(profile.fetch("image_url")).path
    get image_path
    assert_response :success
    assert_equal "image/png", response.media_type

    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision, address: "办公楼二号入口" } }
    assert_redirected_to edit_admins_system_settings_organization_path
    get config_path
    assert_equal profile.merge("address" => "办公楼二号入口"), response.parsed_body.fetch("organization")
    log = Log.where(action: "organization.update", status: "success").order(:id).last
    assert_equal [ admin.id, "Setting", record.id, { "fields" => [ "address" ] } ],
      [ log.actor_id, log.target_type, log.target_id, log.details ]
    get admins_operation_log_path(log)
    assert_select "dd", text: "address"

    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision, announcement: " \n", show_phone_on_homepage: "0" } }
    assert_redirected_to edit_admins_system_settings_organization_path
    get config_path
    profile = response.parsed_body.fetch("organization")
    assert_not profile.key?("announcement")
    assert_equal [ "010-00000000", false ], profile.values_at("mobile", "show_phone_on_homepage")
    assert_equal %w[announcement show_phone_on_homepage], Log.where(action: "organization.update").last.details.fetch("fields")

    app.update!(status: "disabled")
    get config_path
    assert_response :forbidden
    assert_not response.parsed_body.key?("organization")
    get image_path
    assert_response :forbidden
  end

  test "organization text can be saved with invalid storage while image uploads report failure" do
    admin = Admin.create!(username: "organization_admin", role: "super_admin")
    post admin_session_path, params: { admin: { username: admin.username, password: Admin::DEFAULT_PASSWORD } }
    Setting.create!(key: "active_storage", settings: { "service" => "invalid" })

    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision, address: "办公楼一号入口" } }
    assert_redirected_to edit_admins_system_settings_organization_path
    follow_redirect!
    assert_response :success

    record = OrganizationProfile.load_record
    assert_equal "办公楼一号入口", record.settings.fetch("address")
    assert_equal({ "fields" => [ "address" ] }, Log.find_by!(action: "organization.update", target_id: record.id, status: "success").details)

    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision,
      address: "办公楼二号入口", image: fixture_file_upload("storage.png", "image/png")
    } }
    assert_response :service_unavailable
    assert_equal "办公楼一号入口", record.reload.settings.fetch("address")
    assert_not record.organization_image.attached?
    assert_equal [ "success", "failed" ], Log.where(action: "organization.update", target_id: record.id).order(:id).pluck(:status)
  end

  test "only a complete saved map point is public and reopening the edit form retains it" do
    admin = Admin.create!(username: "organization_admin", role: "super_admin")
    post admin_session_path, params: { admin: { username: admin.username, password: Admin::DEFAULT_PASSWORD } }
    app = App.create!(provider: "wechat", appid: "organization-map-demo", status: "active")
    config_path = api_app_configuration_path(app.provider, app.appid)
    longitude = 116.403988
    latitude = 39.914266

    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision,
      address: "验收门店入口", address_longitude: longitude.to_s, address_latitude: latitude.to_s
    } }
    assert_redirected_to edit_admins_system_settings_organization_path
    follow_redirect!
    assert_select "#organization_address_longitude[value=?][disabled]", longitude.to_s
    assert_select "#organization_address_latitude[value=?][disabled]", latitude.to_s
    assert_equal %w[address address_longitude address_latitude], Log.where(action: "organization.update").last.details.fetch("fields")

    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision, address: "二号入口", address_latitude: "91", address_longitude: longitude } }
    assert_response :unprocessable_content
    get config_path
    profile = response.parsed_body.fetch("organization")
    assert_equal [ "验收门店入口", longitude, latitude ], profile.values_at("address", "address_longitude", "address_latitude")

    patch admins_system_settings_organization_path, params: { organization: { revision: OrganizationProfile.new.revision, address_longitude: "", address_latitude: "" } }
    assert_redirected_to edit_admins_system_settings_organization_path
    get config_path
    profile = response.parsed_body.fetch("organization")
    assert_equal "验收门店入口", profile.fetch("address")
    assert_empty profile.slice("address_latitude", "address_longitude")
  end

  test "operators cannot access organization settings or their image directly" do
    admin = Admin.create!(username: "organization_operator", role: "operator")
    post admin_session_path, params: { admin: { username: admin.username, password: Admin::DEFAULT_PASSWORD } }
    get edit_admins_system_settings_organization_path
    assert_response :forbidden
    get image_admins_system_settings_organization_path
    assert_response :forbidden
    assert_no_changes -> { Setting.where(key: OrganizationProfile::KEY).count } do
      patch admins_system_settings_organization_path, params: { organization: { company_name: "无权限修改" } }
      assert_response :forbidden
    end
  end
end
