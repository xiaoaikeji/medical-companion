require "test_helper"

class ContactSettingsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "only root may configure customer service and the client only sees confirmed values" do
    app = App.create!(provider: "wechat", appid: "contact", status: "active")
    path = admins_system_settings_contact_path
    public_path = api_app_configuration_path(app.provider, app.appid)
    input = { contact: { revision: ContactSettings.new.revision, consult_requires_login: "1", consult_corp_id: "wx001", consult_url: "https://work.weixin.qq.com/kfid/xyz" } }
    sign_in Admin.create!(username: "reader", role: "operator")
    patch path, params: input
    assert_response :forbidden
    sign_in create_authorized_admin!(username: "editor")
    get edit_admins_system_settings_contact_path
    assert_response :success
    patch path, params: input
    assert_response :see_other
    patch path, params: input
    assert_response :unprocessable_content
    input[:contact].merge!(revision: ContactSettings.new.revision, consult_url: "https://example.org")
    patch path, params: input
    assert_response :unprocessable_content
    get public_path
    assert_equal true, response.parsed_body.dig("contact", "consult_requires_login")
    assert_equal "https://work.weixin.qq.com/kfid/xyz", response.parsed_body.dig("contact", "consult_url")
    assert_equal %w[appearance appid contact links nickname organization provider staff_tab_bar status tab_bar], response.parsed_body.keys.sort
  end
end
