require "test_helper"
require_relative "../support/wechat_http_test"
require "sidekiq/testing"

class OfficialAccountFansTest < ActionDispatch::IntegrationTest
  include WechatHttpTest
  include Devise::Test::IntegrationHelpers

  setup do
    install_wechat_stubs
    @admin = create_authorized_admin!(username: "fans_admin", sync_fans: true)
    sign_in @admin
    @a, @b = %w[wx1111111111111111 wx2222222222222222].map do |id|
      app = App.create!(provider: "wechat", appid: id, app_type: "official_account", nickname: "服务号 #{id.last}")
      configure_account(app)
      app
    end
    @mini = App.create!(provider: "wechat", appid: "wx3333333333333333", status: "active", appsecret: SecureRandom.hex)
    confirm_platform!(@a, @mini, operator: @admin)
    @ids = %w[first second]
    @profiles = {}
    @requests = []
    @stubs.get("/sns/jscode2session") do |env|
      response_for(openid: @mp_openid || "mp-#{env.params.fetch('js_code')}", unionid: @mp_unionid, session_key: "unused-test-value")
    end
    @stubs.get("/cgi-bin/user/get") do |env|
      @requests << [ env.params["access_token"], env.params["next_openid"] ]
      response_for(@list ? @list.call(env.params["next_openid"]) : { total: @ids.size, count: @ids.size, data: { openid: @ids }, next_openid: "" })
    end
    @stubs.post("/cgi-bin/user/info/batchget") do |env|
      ids = JSON.parse(env.body).fetch("user_list").pluck("openid")
      @sizes ||= []
      @sizes << ids.size
      rows = ids.map { |id| profile(id) }
      response_for(user_info_list: @partial ? rows.drop(1) : rows)
    end
    @stubs.get("/cgi-bin/user/info") { |env| response_for(@profile_error || profile(env.params["openid"])) }
  end
  teardown { remove_wechat_stubs }

  def profile(id)
    { "openid" => id, "subscribe" => 1, "subscribe_time" => 1.day.ago.to_i, "subscribe_scene" => "ADD_SCENE_SEARCH" }.merge(@profiles.fetch(id, {}))
  end

  def sync(app = @a)
    run = OfficialAccountFanSync.create!(app: app, operator: @admin)
    WechatPlatform::FanSyncWorker.new.perform(run.id)
    run.reload
  end

  def fan(app, id)
    OfficialAccountFan.for_app(app).find_by!(user_apps: { openid: id })
  end

  test "按公众号同步、确认、防止重排、筛选详情、历史链接跳转与访问权限" do
    get admins_app_path(@a)
    assert_select "a[href=?]", admins_users_path(app_id: @a.id), text: "粉丝列表"
    get admins_users_path(app_id: @a.id)
    assert_select ".empty-title", "没有找到匹配的用户"
    assert_select "#fan-sync", text: /#{@a.appid}/
    Sidekiq.testing!(:fake) do
      assert_difference("WechatPlatform::FanSyncWorker.jobs.size", 1) do
        2.times { post sync_admins_app_fans_path(@a, q: "张", follow_status: "subscribed", page: 2) }
      end
      assert_redirected_to admins_users_path(app_id: @a.id, q: "张", follow_status: "subscribed", page: 2)
      WechatPlatform::FanSyncWorker.drain
    end
    assert_equal [ [ @a.appid, nil ] ], @requests
    row = fan(@a, "first")
    user = row.user_app.user
    user.update!(nickname: "张女士")
    assert_match(/\A[1-9]\d{7}\z/, user.user_no)
    assert_nil user.last_login_at
    assert_equal 0, row.user_app.sign_in_count
    get admins_users_path(app_id: @a.id, q: "张", follow_status: "subscribed")
    assert_select "table tbody tr", count: 1
    assert_select "a", text: "张女士"
    assert_select "form[role=search] .list-search-actions > button[type=submit] + a.btn[href=?]", admins_users_path, text: "重置筛选"
    assert_select "form[role=search] .list-search-actions + span", text: /上次同步.*已关注/

    get admins_official_account_fans_path(app_id: @a.id, q: "张", status: "subscribed")
    assert_redirected_to admins_users_path(app_id: @a.id, q: "张", follow_status: "subscribed")
    get admins_app_fan_path(@a, row, q: user.user_no, status: "subscribed")
    assert_redirected_to admins_user_path(user, app_id: @a.id, q: user.user_no, follow_status: "subscribed")
    follow_redirect!
    assert_select "h2", text: "张女士"
    assert_select "a[href=?]", admins_users_path(app_id: @a.id, q: user.user_no, follow_status: "subscribed"), text: /返回列表/
    get admins_app_fan_path(@b, row)
    assert_response :not_found
    @b.update!(appsecret: nil)
    get admins_users_path(app_id: @b.id)
    assert_select "#fan-sync", count: 0
    assert_select ".alert-warning", /AppSecret/
    post sync_admins_app_fans_path(@b)
    assert_match(/AppSecret|凭据/, flash[:alert])
    assert_empty OfficialAccountFanSync.where(app: @b)
    post sync_admins_app_fans_path(@mini)
    assert_response :not_found
    %w[operator customer_service].each do |role|
      sign_in create_authorized_admin!(username: "fan_#{role}", role: role)
      get admins_official_account_fans_path(app_id: @a.id)
      assert_redirected_to admins_users_path(app_id: @a.id)
      follow_redirect!
      assert_response :success
      assert_select "#fan-sync", count: 0
      assert_select "button[data-bs-target='#fan-sync']", count: 0
      get admins_app_fan_path(@a, row)
      assert_redirected_to admins_user_path(user, app_id: @a.id)
      follow_redirect!
      assert_response :success
      assert_select "dd", text: "已关注"
      refute_includes response.body, row.user_app.openid
      post sync_admins_app_fans_path(@a)
      assert_response :forbidden
    end
    assert Log.operations_visible_to(@admin).exists?(action: "wechat.fan_sync", target_type: "App", target_id: @a.id)
    assert_not_includes Log.where(action: "wechat.fan_sync").pluck(:details).to_json, "first"
  end

  test "a replacement records the interrupted run once under its own account" do
    old = OfficialAccountFanSync.create!(app: @a, operator: @admin, state: "running", updated_at: 2.hours.ago)
    Sidekiq.testing!(:fake) do
      2.times { post sync_admins_app_fans_path(@a) }
      WechatPlatform::FanSyncWorker.drain
    end
    2.times { WechatPlatform::FanSyncWorker.new.perform(old.id) }
    assert_equal "failed", old.reload.state
    assert_equal "success", OfficialAccountFanSync.where(app: @a).last.state
    failures = Log.where(source: "job", action: "wechat.fan_sync", status: "failed")
    assert_equal [ @a.id, old.id ], [ failures.sole.target_id, failures.sole.details.fetch("sync_id") ]
    get admins_app_path(@a)
    assert_select ".list-group-item", text: /同步公众号粉丝.*失败/, count: 1
    get admins_app_path(@b)
    assert_select ".list-group-item", text: /同步公众号粉丝.*失败/, count: 0
  end

  test "分页每百人取资料、完整名单才核销、其他账号与同步期间的回调不受影响" do
    @ids = [ "gone" ]
    sync
    sync(@b)
    batch = (1..101).map { |n| "page-#{n}" }
    @list = ->(cursor) do
      if cursor.nil?
        { total: 102, count: 101, data: { openid: batch }, next_openid: "next" }
      else
        Wechat::OfficialAccountFans.new(@a).event!("late", "subscribe", 2.seconds.ago.to_i, nil)
        { total: 102, count: 1, data: { openid: [ "last" ] }, next_openid: "" }
      end
    end
    run = sync
    assert_equal "success", run.state
    assert_equal [ 100, 1, 1 ], @sizes.last(3)
    assert_equal [ nil, "next" ], @requests.last(2).map(&:last)
    assert_not fan(@a, "gone").subscribed?
    assert_nil fan(@a, "gone").unsubscribed_at
    assert fan(@a, "late").subscribed?
    assert fan(@b, "gone").subscribed?
    assert_equal 103, run.fan_count
  end

  test "名单截断、游标循环、资料缺行均不能标记名单外的关注者取关，旧失败任务不覆盖新的成功" do
    sync
    @list = ->(_) { { total: 3, count: 0, next_openid: "" } }
    old = sync
    assert_equal "failed", old.state
    assert fan(@a, "second").subscribed?
    @list = ->(_) { { total: 4, count: 1, data: { openid: [ "first" ] }, next_openid: "again" } }
    assert_equal "failed", sync.state
    @list = nil
    @partial = true
    assert_raises(HttpConnection::Unavailable) { sync }
    assert fan(@a, "second").subscribed?
    @partial = false
    @ids.clear
    assert_equal "success", sync.state
    assert_not fan(@a, "second").subscribed?
    count = @requests.size
    WechatPlatform::FanSyncWorker.new.perform(old.id)
    assert_equal count, @requests.size
  end

  test "保留已有用户映射，两个公众号收到同一 UnionID 也不会合并身份" do
    user = User.create!(platform: "wechat", nickname: "已有用户")
    identity = UserApp.create!(user: user, app: @a, openid: "first", unionid: "historic", sign_in_count: 1)
    @profiles["first"] = { "unionid" => "historic" }
    sync
    sync(@b)
    assert_equal user.id, fan(@a, "first").user_app.user_id
    assert_equal "historic", identity.reload.unionid
    assert_not_equal user.id, fan(@b, "first").user_app.user_id
    assert_no_difference("User.count") { sync(@b) }
  end

  test "验签回调检查应用归属、重复与晚到顺序，保留扫码来源和实际取关时间" do
    id = "subscriber-demo"
    time = 2.hours.ago.to_i
    push_event = ->(event, at, path_app = @a, tamper = false) do
      xml = "<xml><ToUserName>gh_#{@a.appid}</ToUserName><FromUserName>#{id}</FromUserName><MsgType>event</MsgType><Event>#{event}</Event><EventKey>qrscene_example</EventKey><CreateTime>#{at}</CreateTime></xml>"
      signed_push(api_wechat_official_account_messages_path(appid: path_app.appid), xml, tamper: tamper)
    end
    Sidekiq.testing!(:fake) do
      2.times { push_event.call("subscribe", time) }
      queued = OfficialAccountFanEvent.sole
      assert_equal [ queued.id ], WechatPlatform::FanEventWorker.jobs.last.fetch("args")
      assert_not_equal id, queued.openid_before_type_cast
      WechatPlatform::FanEventWorker.drain
      assert_empty OfficialAccountFanEvent.all
    end
    Sidekiq.testing!(:inline) do
      push_event.call("subscribe", time, @b)
      assert_response :forbidden
      push_event.call("subscribe", time, @a, true)
      assert_response :forbidden
      assert_empty OfficialAccountFan.for_app(@b)
      2.times { push_event.call("subscribe", time) }
      assert_response :success
      assert_equal "example", fan(@a, id).channel
      push_event.call("unsubscribe", time + 50)
      push_event.call("subscribe", time + 25)
      assert_not fan(@a, id).subscribed?
      assert_equal time + 50, fan(@a, id).unsubscribed_at.to_i
      @profile_error = { errcode: 48001 }
      push_event.call("subscribe", time + 60)
      assert fan(@a, id).subscribed?
      assert_nil fan(@a, id).unsubscribed_at
      assert_equal 1, OfficialAccountFan.count
    end
  end

  test "微信拒绝同步在原页保留历史与原因，清除密钥后排队任务不读取微信" do
    sync
    @list = ->(_) { { errcode: 48001 } }
    rejected = sync
    assert_equal "failed", rejected.state
    get admins_users_path(app_id: @a.id)
    assert_select ".alert-warning", /48001/
    assert_select "tbody tr", count: 2
    assert_select "button", text: /同步已有粉丝/
    queued = OfficialAccountFanSync.create!(app: @a, operator: @admin)
    @a.update!(appsecret: nil)
    before = @requests.size
    WechatPlatform::FanSyncWorker.new.perform(queued.id)
    assert_equal before, @requests.size
    assert_equal "failed", queued.reload.state
    get admins_users_path(app_id: @a.id)
    assert_select "tbody tr", count: 2
    assert_select "#fan-sync", count: 0
  end

  test "同一开放平台共享组内先关注后登录与先登录后关注均关联同一用户，不共享或平台冲突保持独立" do
    Setting.create!(key: "wechat", settings: { "unionid_app_groups" => [ [ @a.appid, @mini.appid ] ] })
    @ids = %w[oa-first]
    @profiles["oa-first"] = { "unionid" => "shared-u1" }
    sync(@a)
    oa_user = fan(@a, "oa-first").user_app.user
    assert_nil oa_user.last_login_at
    assert_equal 0, fan(@a, "oa-first").user_app.sign_in_count

    @mp_openid = "mp-first"
    @mp_unionid = "shared-u1"
    post api_mini_program_session_path(@mini.appid), params: { code: "c1" }, as: :json
    assert_response :created
    assert_equal oa_user.user_no, response.parsed_body.fetch("user_no")
    assert_equal 2, oa_user.user_apps.count
    assert_not_nil oa_user.reload.last_login_at

    # Login first, then follow another openid/unionid via OA
    @mp_openid = "mp-second"
    @mp_unionid = "shared-u2"
    post api_mini_program_session_path(@mini.appid), params: { code: "c2" }, as: :json
    assert_response :created
    mp_user_no = response.parsed_body.fetch("user_no")
    @profiles["oa-second"] = { "unionid" => "shared-u2" }
    Wechat::OfficialAccountFans.new(@a).event!("oa-second", "subscribe", Time.current.to_i, "qr-1")
    oa_second = fan(@a, "oa-second")
    assert_equal mp_user_no, oa_second.user_app.user.user_no
    assert_equal "qr-1", oa_second.qr_scene

    # Unshared official account @b with same unionid must stay separate
    @ids = %w[oa-unshared]
    @profiles["oa-unshared"] = { "unionid" => "shared-u2" }
    sync(@b)
    assert_not_equal oa_second.user_app.user_id, fan(@b, "oa-unshared").user_app.user_id

    # Conflicting open_platform_account_id in the same group prevents linking
    op1 = OpenPlatformAccount.create!(open_appid: "wxopen111111111111", name: "平台1", created_via_app: @a, operator: @admin)
    op2 = OpenPlatformAccount.create!(open_appid: "wxopen222222222222", name: "平台2", created_via_app: @mini, operator: @admin)
    @a.update!(open_platform_account: op1)
    @mini.update!(open_platform_account: op2)
    @mp_openid = "mp-conflict"
    @mp_unionid = "shared-u3"
    post api_mini_program_session_path(@mini.appid), params: { code: "c3" }, as: :json
    assert_response :created
    conflict_user_no = response.parsed_body.fetch("user_no")
    @profiles["oa-conflict"] = { "unionid" => "shared-u3" }
    Wechat::OfficialAccountFans.new(@a).event!("oa-conflict", "subscribe", Time.current.to_i, nil)
    assert_not_equal conflict_user_no, fan(@a, "oa-conflict").user_app.user.user_no
  end

  test "暂缺 UnionID 后补齐时归并纯粉丝并保留业务与渠道记录，同步期间变更共享设置立即中止" do
    group = Setting.create!(key: "wechat", settings: { "unionid_app_groups" => [ [ @a.appid, @mini.appid ] ] })

    # Case 1: OA follows without unionid, MP logs in with unionid, then OA syncs with unionid -> merges pure fan into MP user
    @ids = %w[oa-missing-u]
    @profiles["oa-missing-u"] = {}
    sync(@a)
    pure_fan_user = fan(@a, "oa-missing-u").user_app.user
    oa_identity_id = fan(@a, "oa-missing-u").user_app_id

    @mp_openid = "mp-has-u"
    @mp_unionid = "backfill-u1"
    post api_mini_program_session_path(@mini.appid), params: { code: "c4" }, as: :json
    assert_response :created
    mp_user = UserApp.for_app(@mini).find_by!(openid: "mp-has-u").user
    assert_not_equal pure_fan_user.id, mp_user.id

    @profiles["oa-missing-u"] = { "unionid" => "backfill-u1", "qr_scene_str" => "poster_a" }
    assert_equal "success", sync(@a).state
    assert_nil User.find_by(id: pure_fan_user.id)
    reattached = UserApp.find(oa_identity_id)
    assert_equal mp_user.id, reattached.user_id
    assert_equal "poster_a", reattached.official_account_fan.qr_scene

    # Case 2: MP logs in without unionid, OA follows with unionid, then MP logs in with unionid -> merges pure fan into MP user
    @mp_openid = "mp-no-u"
    @mp_unionid = nil
    post api_mini_program_session_path(@mini.appid), params: { code: "c5" }, as: :json
    assert_response :created
    mp2_user = UserApp.for_app(@mini).find_by!(openid: "mp-no-u").user

    @ids = %w[oa-has-u]
    @profiles["oa-has-u"] = { "unionid" => "backfill-u2", "qr_scene_str" => "poster_b" }
    sync(@a)
    pure_fan2_id = fan(@a, "oa-has-u").user_app.user_id
    assert_not_equal mp2_user.id, pure_fan2_id

    @mp_openid = "mp-no-u"
    @mp_unionid = "backfill-u2"
    post api_mini_program_session_path(@mini.appid), params: { code: "c6" }, as: :json
    assert_response :created
    assert_equal mp2_user.user_no, response.parsed_body.fetch("user_no")
    assert_nil User.find_by(id: pure_fan2_id)
    assert_equal mp2_user.id, fan(@a, "oa-has-u").user_app.user_id

    # Case 3: Sharing settings change mid-sync rejects stale unionid
    @ids = %w[oa-mid-change]
    @profiles["oa-mid-change"] = { "unionid" => "mid-u" }
    @list = ->(_cursor) do
      { total: 1, count: 1, data: { openid: @ids }, next_openid: "" }
    end
    original_post = @stubs
    # Mutate sharing group when batchget runs
    @stubs.post("/cgi-bin/user/info/batchget") do |env|
      group.update!(settings: { "unionid_app_groups" => [] })
      ids = JSON.parse(env.body).fetch("user_list").pluck("openid")
      response_for(user_info_list: ids.map { |id| profile(id) })
    end
    failed_sync = sync(@a)
    assert_equal "failed", failed_sync.state
    assert_match(/共享设置已变更/, failed_sync.error)
    assert_nil UserApp.for_app(@a).find_by(openid: "oa-mid-change")
  end
end
