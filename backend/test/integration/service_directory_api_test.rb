require "test_helper"
require "active_record/testing/query_assertions"

class ServiceDirectoryApiTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @a, @b = %w[A B].map { |key| App.create!(provider: "wechat", status: "active", appid: "demo#{key}") }
    @x, @y = Array.new(2) { User.create!(platform: "wechat", mobile: "10000000001", login_profile: { region: { city: "苏州" }, device_model: "匿名示例" }) }
    @xa = header(@x, @a)
    @xb = header(@x, @b)
    @yb = header(@y, @b)
    @hz = node(33, "杭州市")
    @nc = node(36, "南昌市")
    @west = node(3301, "西湖区", @hz)
    @near = node(3601, "西湖区", @nc)
    @east = node(3302, "上城区", @hz)
    @booking = Setting.create!(key: "booking", settings: { "hospital_enabled" => true, "hidden" => "private-data" })
  end

  test "guests see only open entries, the public default and switching rules without account access" do
    assert_equal [ [], nil, false, false, "暂无可预约地区" ], public_options.values_at("areas", "current_area_id", "can_switch", "needs_selection", "message")
    @west.update!(enabled: true)
    assert_equal [ @west.id, false, false, nil ], public_options.values_at("current_area_id", "can_switch", "needs_selection", "message")
    @nc.update!(enabled: true, is_hot: true)
    @booking.update!(settings: { default_area_id: @hz.id, hidden: "private-data" })
    result = public_options
    assert_equal [ nil, true, true ], result.values_at("current_area_id", "can_switch", "needs_selection")
    assert_equal [
      { "id" => @nc.id, "name" => "南昌市", "path" => "南昌市", "hot" => true },
      { "id" => @west.id, "name" => "西湖区", "path" => "杭州市 / 西湖区", "hot" => false }
    ], result["areas"]

    @booking.update!(settings: { default_area_id: @west.id })
    select_id(@nc.id)
    assert_response :ok
    assert_equal @west.id, public_options(@b, user_id: @x.id, area_id: @nc.id)["current_area_id"]
    assert_equal @nc.id, options(@b, @xb)["current_area_id"]
    @nc.update!(enabled: false)
    assert_equal @west.id, public_options["current_area_id"]
    assert options["previous_unavailable"]
    assert_equal @nc.id, @x.reload.login_profile["last_area_id"]
  end

  test "public access is scoped to available WeChat mini programs and never downgrades supplied credentials" do
    App.create!(provider: "douyin", appid: "other_platform", status: "active")
    App.create!(provider: "wechat", app_type: "official_account", appid: "official", status: "active")
    %w[not_bound other_platform official].each do |appid|
      get api_mini_program_public_areas_path(appid)
      assert_response :not_found
    end

    @hz.update!(enabled: true)
    @nc.update!(enabled: true)
    select_id(@nc.id)
    assert_response :ok
    path = api_mini_program_public_areas_path(@a.appid)
    get path, headers: @xa
    assert_response :ok
    assert_nil response.parsed_body["current_area_id"]
    get path, headers: @xb
    assert_response :unauthorized
    travel 31.days do
      get path, headers: @xa
      assert_response :unauthorized
      assert_equal "session_expired", response.parsed_body["code"]
    end
    @x.update!(status: "disabled")
    get path, headers: @xa
    assert_response :forbidden
    assert_equal "account_disabled", response.parsed_body["code"]
    @a.update!(status: "disabled")
    get path
    assert_response :forbidden
    assert_equal({ "provider" => "wechat", "appid" => @a.appid, "status" => "disabled" }, response.parsed_body)
  end

  test "public rate limit is scoped to application and client, separate from authenticated requests" do
    counters = ActiveSupport::Cache::MemoryStore.new
    store = Api::MiniProgram::PublicAreasController.cache_store
    store.define_singleton_method(:increment) { |key, *args, **options| counters.increment(key, *args, **options) }
    ip = "192.0.2.13"
    counters.write("rate-limit:api/mini_program/public_areas:#{@a.id}:#{ip}", 599)
    2.times do |index|
      get api_mini_program_public_areas_path(@a.appid), headers: { "REMOTE_ADDR" => ip }
      assert_response(index.zero? ? :ok : :too_many_requests)
    end
    assert_equal "60", response.headers["Retry-After"]
    assert_equal "rate_limited", response.parsed_body["code"]
    get api_mini_program_public_areas_path(@b.appid), headers: { "REMOTE_ADDR" => ip }
    assert_response :ok
    get api_mini_program_public_areas_path(@a.appid), headers: { "REMOTE_ADDR" => "192.0.2.14" }
    assert_response :ok
    get api_mini_program_areas_path(@a.appid), headers: @xa.merge("REMOTE_ADDR" => ip)
    assert_response :ok
  ensure
    store&.singleton_class&.remove_method(:increment)
  end

  test "guest cannot read personal areas or hospitals or select, including with a PATCH override" do
    @hz.update!(enabled: true)
    get api_mini_program_areas_path(@a.appid)
    assert_response :unauthorized
    get api_mini_program_hospitals_path(@a.appid, area_id: @hz.id)
    assert_response :unauthorized
    path = api_mini_program_area_selection_path(@a.appid)
    body = { area_id: @hz.id }
    patch path, params: body, as: :json
    assert_response :unauthorized
    override = { "X-HTTP-Method-Override" => "PATCH" }
    post path, headers: override, params: body, as: :json
    assert_response :unauthorized
    post path, headers: @xa, params: body, as: :json
    assert_response :not_found
    post path, headers: @xa.merge(override), params: body.merge(user_id: @y.id), as: :json
    assert_response :bad_request
    refute @x.reload.login_profile.key?("last_area_id")
    post path, headers: @xa.merge(override), params: body, as: :json
    assert_response :ok
    assert_equal @hz.id, response.parsed_body["current_area_id"]
    assert_equal @hz.id, @x.reload.login_profile["last_area_id"]
    refute @y.reload.login_profile.key?("last_area_id")
  end

  test "I01 valid manual over default and fallback never overwrites region or stale manual" do
    assert_equal "暂无可预约地区", options["message"]
    @hz.update!(enabled: true)
    assert_equal [ @hz.id, false, false ], options.values_at("current_area_id", "can_switch", "needs_selection")
    @nc.update!(enabled: true)
    assert_equal [ nil, true, true ], options.values_at("current_area_id", "can_switch", "needs_selection")
    @booking.update!(settings: { default_area_id: @hz.id })
    assert_equal @hz.id, options["current_area_id"]
    refute @x.reload.login_profile.key?("last_area_id")
    select_id(@nc.id)
    assert_response :ok
    assert_equal({ "region" => { "city" => "苏州" }, "device_model" => "匿名示例", "last_area_id" => @nc.id }, @x.reload.login_profile)
    assert_equal @nc.id, options(@b, @xb)["current_area_id"]
    assert_equal @hz.id, options(@b, @yb)["current_area_id"]
    refute @y.reload.login_profile.key?("last_area_id")
    select_id(@hz.id, user_id: @y.id)
    assert_response :bad_request
    assert_equal @nc.id, @x.reload.login_profile["last_area_id"]
    @nc.update!(enabled: false)
    assert_equal [ @hz.id, true, true ], options.values_at("current_area_id", "previous_unavailable", "confirm_service_location")
    assert_equal @nc.id, @x.reload.login_profile["last_area_id"]
    select_id(@nc.id)
    assert_response :unprocessable_content
    @hz.update!(enabled: false)
    assert_nil options["current_area_id"]
    assert_equal "暂无可预约地区", options["message"]
  end

  test "I02 city, district, sibling and direct assignment are distinct; off, empty and invalid differ" do
    @hz.update!(enabled: true)
    @nc.update!(enabled: true)
    campuses = [ @hz, @west, @near, @east ].map { |area| campus(area) }
    assert_equal [ campuses[0].id, campuses[1].id, campuses[3].id ], ids(@hz)
    assert_equal [ campuses[2].id ], ids(@nc)
    assert_equal [ campuses[2].id ], ids(@nc, @b, @xb)
    search(@west.id)
    assert_response :unprocessable_content
    @west.update!(enabled: true)
    assert_equal [ campuses[1].id ], ids(@west)
    @hz.update!(enabled: false)
    assert_equal [ campuses[1].id ], ids(@west)
    search(@hz.id)
    assert_response :unprocessable_content
    campuses[1].update!(enabled: false)
    assert_no_difference("Hospital.count") { assert_equal "empty", search(@west.id)["status"] }
    campuses[1].update!(deleted_at: Time.current)
    assert_empty ids(@west)
    campuses[1].update!(deleted_at: nil)
    assert_empty ids(@west)
    campuses[1].update!(enabled: true)
    assert_equal [ campuses[1].id ], ids(@west)
    search(@west.id, q: "无此院区")
    assert_includes response.body, "手动填写"
    [ {}, { hospital_enabled: "true" }, { hospital_enabled: false } ].each do |settings|
      @booking.update!(settings: settings)
      assert_equal "closed", search(@west.id)["status"]
      refute_includes response.body, campuses[1].name
    end
  end

  test "I02 stable ties paginate without repeats or private fields" do
    @hz.update!(enabled: true)
    all = (1..23).map { |n| campus(@west, title: "测试医院#{n}").id }
    first = search(@hz.id)
    assert first["has_more"]
    second = search(@hz.id, page: 2)
    refute second["has_more"]
    assert_equal all, (first["items"] + second["items"]).pluck("id")
    assert_equal %w[address area_id area_name id name], second["items"].first.keys.sort
    assert_empty search(@hz.id, q: "%")["items"]
    search(@hz.id, page: "0")
    assert_response :bad_request
  end

  test "I03 separate applications, credentials, account state, disabled application and expiry" do
    get api_mini_program_areas_path("not_bound"), headers: @xa
    assert_response :not_found
    get api_mini_program_areas_path(@a.appid), headers: @xb
    assert_response :unauthorized
    get api_mini_program_hospitals_path(@b.appid, area_id: @hz.id), headers: @xa
    assert_response :unauthorized
    @b.update!(status: "disabled")
    get api_mini_program_areas_path(@b.appid), headers: @xb
    assert_response :forbidden
    travel 31.days do
      select_id(@hz.id)
      assert_response :unauthorized
    end
    @x.update!(status: "disabled")
    select_id(@hz.id)
    assert_response :forbidden
    refute @x.reload.login_profile.key?("last_area_id")
  end

  private

  def public_options(app = @a, **query)
    assert_no_queries_match(/"users"|"user_apps"|\b(?:INSERT|UPDATE|DELETE)\b/i) do
      get api_mini_program_public_areas_path(app.appid), params: query
    end
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    result = response.parsed_body
    assert_equal %w[areas can_switch confirm_service_location current_area_id message needs_selection notice previous_unavailable], result.keys.sort
    assert_equal [ false, false, nil ], result.values_at("previous_unavailable", "confirm_service_location", "notice")
    result
  end

  def header(person, app)
    ua = UserApp.create!(user: person, app: app, openid: "test_#{person.id}_#{app.id}")
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(ua).fetch(:token)}" }
  end

  def node(n, text, parent = nil)
    Area.create!(src: "fixture", src_id: n, fullname: text, name: text, parent: parent, note: "private-data")
  end

  def campus(area, title: "测试医院")
    Hospital.create!(area: area, name: title, address: "演示地址", enabled: true, note: "private-data")
  end

  def select_id(id, **extra)
    patch api_mini_program_area_selection_path(@a.appid), headers: @xa, params: { area_id: id }.merge(extra), as: :json
  end

  def options(app = @a, session = @xa)
    get api_mini_program_areas_path(app.appid), headers: session
    assert_response :ok
    refute_includes response.body, "private-data"
    refute_includes response.body, "login_profile"
    response.parsed_body
  end

  def search(id, app = @a, session = @xa, **options)
    get api_mini_program_hospitals_path(app.appid, area_id: id, **options), headers: session
    refute_includes response.body, "private-data"
    response.parsed_body
  end

  def ids(area, *args)
    rows = search(area.id, *args)
    assert_response :ok
    rows["items"].pluck("id")
  end
end
