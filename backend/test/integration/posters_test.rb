require "test_helper"
require_relative "../support/wechat_http_test"
require_relative "../support/poster_files"

class PostersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include WechatHttpTest
  include PosterFiles
  setup do
    install_wechat_stubs
    @admin = create_authorized_admin!(username: "poster_admin")
    sign_in @admin
    @apps = %w[wxPosterA wxPosterB].map do |appid|
      app = App.create!(provider: "wechat", status: "active", appid: appid, nickname: appid)
      configure_account(app)
      app
    end
  end
  teardown { remove_wechat_stubs }

  def target(app = @apps.first, query = "event_id=store")
    { target_kind: "mini_program", app_id: app.id, page_path: "pages/registration/index", page_query: query }
  end

  test "旧海报有确认入口，删除保留操作日志且限超级管理员" do
    file = poster_file
    post admins_posters_path, params: { poster: { name: "旧活动海报", background: Rack::Test::UploadedFile.new(file.tempfile.path, file.content_type) } }
    poster = Poster.sole
    get edit_admins_poster_path(poster)
    assert_select "button[data-bs-target='#delete-poster-confirmation']", "删除"
    assert_select "#delete-poster-confirmation [data-admin-confirm-form='delete-poster-form']", text: "确认删除"
    sign_in Admin.create!(username: "poster_ops", role: "operator")
    assert_no_difference "Poster.count" do
      delete admins_poster_path(poster)
      assert_response :forbidden
    end
    sign_in @admin
    assert_difference "Poster.count", -1 do
      delete admins_poster_path(poster)
      assert_redirected_to admins_posters_path
    end
    log = Log.operations_visible_to(@admin).find_by!(action: "poster.delete", target_id: poster.id)
    assert_equal @admin.id, log.actor_id
  end

  test "empty upload edit save and private background work without public storage URLs" do
    get admins_posters_path
    assert_response :success
    assert_select ".empty-title", "还没有海报"
    file = poster_file
    post admins_posters_path, params: { poster: { name: "社区公益宣传", background: Rack::Test::UploadedFile.new(file.tempfile.path, file.content_type) } }
    poster = Poster.last
    assert_redirected_to edit_admins_poster_path(poster)
    patch admins_poster_path(poster), params: { poster: target.merge(name: "社区公益宣传", qr_x: 550, qr_y: 950, qr_size: 200) }
    assert_redirected_to edit_admins_poster_path(poster)
    get edit_admins_poster_path(poster)
    assert_select "[data-poster-position-error][hidden][role=alert]"
    assert_select "[data-poster-status][role=status]"
    assert_select "#poster_qr_x[value='550']"
    assert_select "#poster_page_query[value='event_id=store']"
    get background_admins_poster_path(poster)
    assert_response :success
    assert_equal "image/png", response.media_type
    assert_includes response.headers["Cache-Control"], "no-store"
    sign_out @admin
    get background_admins_poster_path(poster)
    assert_redirected_to new_admin_session_path
  end

  test "wide banner creation and smaller background replacement fit layout while manual invalid coordinates fail safely" do
    banner_file = poster_file(width: 2000, height: 100)
    post admins_posters_path, params: { poster: { name: "活动横幅", background: Rack::Test::UploadedFile.new(banner_file.tempfile.path, banner_file.content_type) } }
    banner = Poster.last
    assert_redirected_to edit_admins_poster_path(banner)
    assert_equal [ 2000, 100 ], [ banner.image_width, banner.image_height ]
    assert_operator banner.qr_y, :>=, 0
    assert_operator banner.qr_x + banner.qr_size, :<=, 2000
    assert_operator banner.qr_y + banner.qr_size, :<=, 100

    tall_file = poster_file(width: 1080, height: 1620)
    post admins_posters_path, params: { poster: { name: "竖版海报", background: Rack::Test::UploadedFile.new(tall_file.tempfile.path, tall_file.content_type) } }
    poster = Poster.last
    assert_redirected_to edit_admins_poster_path(poster)
    square_file = poster_file(width: 800, height: 800)
    patch admins_poster_path(poster), params: { poster: {
      name: poster.name, qr_x: poster.qr_x, qr_y: poster.qr_y, qr_size: poster.qr_size,
      background: Rack::Test::UploadedFile.new(square_file.tempfile.path, square_file.content_type)
    } }
    assert_redirected_to edit_admins_poster_path(poster)
    assert_equal [ 800, 800, 541, 541, 259 ], poster.reload.attributes.values_at("image_width", "image_height", "qr_x", "qr_y", "qr_size")

    original_blob = poster.background.blob
    another_file = poster_file(width: 600, height: 600)
    patch admins_poster_path(poster), params: { poster: {
      name: poster.name, qr_x: 790, qr_y: 541, qr_size: 259,
      background: Rack::Test::UploadedFile.new(another_file.tempfile.path, another_file.content_type)
    } }
    assert_response :unprocessable_content
    assert_includes response.body, "二维码必须完整放在底图内"
    assert_includes response.body, "原图 800 × 800 像素"
    assert_equal original_blob, poster.reload.background.blob
  end

  test "codes and caches isolate applications paths and query and reject missing credentials" do
    requests = []
    @stubs.post("/wxa/getwxacode") do |env|
      body = JSON.parse(env.body)
      assert_equal "release", body["env_version"]
      assert_equal 1280, body["width"]
      requests << [ env.params["access_token"], body["path"] ]
      [ 200, { "Content-Type" => "image/png" }, File.binread(file_fixture("storage.png")) + env.params["access_token"] ]
    end
    [ target, target(@apps.last), target, target(@apps.first, "event_id=esports") ].each do |value|
      post admins_poster_code_path, params: { target: value }, as: :json
      assert_response :success
      assert_includes Base64.decode64(response.parsed_body["image"].split(",").last), App.find(value[:app_id]).appid
    end
    assert_equal [ [ "wxPosterA", "pages/registration/index?event_id=store" ], [ "wxPosterB", "pages/registration/index?event_id=store" ], [ "wxPosterA", "pages/registration/index?event_id=esports" ] ], requests
    @apps.first.update!(appsecret: nil)
    post admins_poster_code_path, params: { target: target }, as: :json
    assert_response :unprocessable_content
    assert_equal 3, requests.size
  end

  test "existing official account code must belong to selected account" do
    official = App.create!(provider: "wechat", app_type: "official_account", status: "active", appid: "wxPosterOfficial")
    code = OfficialAccountQrcode.create!(app: official, name: "公益宣传报名", scene: "qd_123456abcdef", url: "https://weixin.qq.com/q/demo", ticket: "local-ticket")
    value = { target_kind: "official_account", app_id: official.id, official_account_qrcode_id: code.id }
    post admins_poster_code_path, params: { target: value }, as: :json
    assert_response :success
    assert_equal code.png, Base64.decode64(response.parsed_body["image"].split(",").last)
    post admins_poster_code_path, params: { target: value.merge(app_id: @apps.first.id) }, as: :json
    assert_response :unprocessable_content
  end

  test "WeChat errors do not persist or discard draft and retries can succeed" do
    calls = 0
    @stubs.post("/wxa/getwxacode") do
      calls += 1
      calls == 1 ? response_for(errcode: 45009) : [ 200, { "Content-Type" => "image/png" }, File.binread(file_fixture("storage.png")) ]
    end
    assert_no_difference "Poster.count" do
      post admins_poster_code_path, params: { target: target }, as: :json
      assert_response :unprocessable_content
      post admins_poster_code_path, params: { target: target }, as: :json
      assert_response :success
    end
    post admins_poster_code_path, params: { target: target.merge(page_path: "/bad") }, as: :json
    assert_response :unprocessable_content
    post admins_poster_code_path, params: { target: target.merge(page_query: "x=" + "a" * 128) }, as: :json
    assert_response :unprocessable_content
  end

  test "direct credential errors remain actionable and disabled apps cannot reuse cached images" do
    app = App.create!(provider: "wechat", status: "active", appid: "wxPosterDirect", appsecret: "local-direct-secret")
    app.create_app_authorization!(original_id: "gh_archived", revoked_at: 1.day.ago)
    calls = 0
    @stubs.post("/cgi-bin/stable_token") { response_for(access_token: "direct-poster", expires_in: 7200) }
    @stubs.post("/wxa/getwxacode") do |env|
      calls += 1
      assert_equal "direct-poster", env.params["access_token"]
      [ 200, { "Content-Type" => "image/png" }, File.binread(file_fixture("storage.png")) ]
    end
    2.times do
      post admins_poster_code_path, params: { target: target(app) }, as: :json
      assert_response :success
    end
    assert_equal 1, calls
    app.update!(status: "disabled")
    post admins_poster_code_path, params: { target: target(app) }, as: :json
    assert_response :unprocessable_content
    app.update!(status: "active")
    App.connection.execute("UPDATE apps SET appsecret = 'broken-ciphertext' WHERE id = #{Integer(app.id)}")
    post admins_poster_code_path, params: { target: target(app) }, as: :json
    assert_response :unprocessable_content
    assert_includes response.parsed_body["error"], "解密失败"
    assert_equal 1, calls
  end

  test "non super administrators cannot see menu or directly use any poster endpoint" do
    poster = Poster.new
    PosterSaving.call(poster, attributes: { name: "公益宣传" }, file: poster_file, actor: @admin)
    %w[operator customer_service].each do |role|
      sign_in Admin.create!(username: "poster_#{role}", role: role)
      get admins_root_path
      assert_select "a[href=?]", admins_posters_path, count: 0
      [ admins_posters_path, new_admins_poster_path, edit_admins_poster_path(poster), background_admins_poster_path(poster) ].each do |path|
        get path
        assert_response :forbidden
      end
      post admins_posters_path, params: { poster: { name: "blocked" } }
      assert_response :forbidden
      patch admins_poster_path(poster), params: { poster: { name: "blocked" } }
      assert_response :forbidden
      post admins_poster_code_path, params: { target: target }, as: :json
      assert_response :forbidden
    end
  end

  test "list shows target on narrow screens, new keeps the page, and failed saves keep the saved name in delete confirmation" do
    poster = Poster.new
    PosterSaving.call(poster, attributes: { name: "公益宣传" }, file: poster_file, actor: @admin)
    get admins_posters_path(page: 1)
    assert_select "a[href=?]", new_admins_poster_path(page: 1)
    assert_select "td .d-md-none .badge", "尚未设置"
    assert_select "td .d-md-none", /未指定应用/
    assert_select "td .d-xl-none", /更新于/
    assert_equal %w[ID 海报 尺寸 扫码目标 目标应用 更新时间 操作], css_select(".poster-list-table th").map { |th| th.text.strip }
    PosterSaving.call(poster, attributes: target.merge(name: "公益宣传"), actor: @admin)
    get admins_posters_path(page: 1)
    assert_select "td .d-md-none", /#{Regexp.escape(@apps.first.display_name)}/
    assert_select "td.d-md-table-cell", @apps.first.display_name
    get new_admins_poster_path(page: 1)
    assert_select "form[action=?]", admins_posters_path(page: 1)
    assert_select ".card-footer a[href=?]", admins_posters_path(page: 1), text: "取消"
    assert_select ".col-lg-5 #poster_name"
    assert_select ".col-lg-5 [data-poster-background]"
    patch admins_poster_path(poster), params: { poster: { name: "" } }
    assert_response :unprocessable_content
    assert_select "#delete-poster-confirmation .text-break", "公益宣传"
  end
end
