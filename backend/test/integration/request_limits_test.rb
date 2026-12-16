require "test_helper"

class RequestLimitsTest < ActionDispatch::IntegrationTest
  test "limits separate staff accounts, applications and login from logout" do
    counters = ActiveSupport::Cache::MemoryStore.new
    store = Admins::SessionsController.cache_store
    store.define_singleton_method(:increment) { |key, *args, **options| counters.increment(key, *args, **options) }
    ip = "192.0.2.13"
    headers = { "REMOTE_ADDR" => ip }
    clerk = Admin.create!(username: "clerk", role: "operator")
    counters.write("rate-limit:admins/sessions:account-source:#{ip}:#{Digest::SHA256.hexdigest("other")}", 12)

    post admin_session_path, params: { admin: { username: " OTHER ", password: "example" } }, headers: headers
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
    assert_select "[role=alert]", text: /频繁/
    post admin_session_path, params: { admin: { username: clerk.username, password: Admin::DEFAULT_PASSWORD } }, headers: headers
    assert_redirected_to admins_root_path

    app, other = %w[one two].map { |name| App.create!(provider: "wechat", appid: "limits_#{name}", status: "active") }
    counters.write("rate-limit:api/mini_program/sessions:#{app.id}:#{ip}", 180)
    post api_mini_program_session_path(app.appid), params: { code: "fixture" }, headers: headers, as: :json
    assert_response :too_many_requests
    assert_equal "rate_limited", response.parsed_body.fetch("code")
    delete api_mini_program_session_path(app.appid), headers: headers
    assert_response :no_content

    counters.write("rate-limit:api/app_configurations:#{app.id}:#{ip}", 600)
    get api_app_configuration_path("wechat", app.appid), headers: headers
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
    get api_app_configuration_path("wechat", other.appid), headers: headers
    assert_response :success
  ensure
    store&.singleton_class&.remove_method(:increment)
  end
end
