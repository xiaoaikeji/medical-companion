require "test_helper"
require_relative "../support/wechat_http_test"
require "sidekiq/testing"

class PeizhenFanSyncTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include WechatHttpTest

  setup do
    install_wechat_stubs
    @admin = create_authorized_admin!(username: "sync_owner", sync_fans: true)
    sign_in @admin
    @grant = Setting.find_by!(key: "admin_user_access:#{@admin.id}")
    @oa, @peer = %w[source peer].map do |id|
      configure_account(App.create!(provider: "wechat", app_type: "official_account", appid: id))
    end
    confirm_platform!(@oa, @peer, operator: @admin)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ [ @oa.appid, @peer.appid ] ] })
    @user = User.create!(platform: "wechat")
    @identity = UserApp.create!(app: @peer, user: @user, openid: "out-of-scope", unionid: "common")
    @fan = OfficialAccountFan.create!(user_app: @identity, observed_at: 2.days.ago, subscribed: true)
    @requests = []
  end

  teardown { remove_wechat_stubs }

  test "P07 a scoped super cannot enqueue or reuse an old fan URL, even with the sync flag" do
    change_grant(app_ids: [ @oa.id ])
    get admins_users_path(app_id: @oa.id)
    assert_response :ok
    assert_select "#fan-sync, #fan-sync-form", count: 0
    [ admins_official_account_fans_path(app_id: @peer.id), admins_app_fan_path(@peer, @fan) ].each do |path|
      get path
      assert_response :not_found
    end
    Sidekiq.testing!(:fake) do
      assert_no_difference [ "WechatPlatform::FanSyncWorker.jobs.size", "OfficialAccountFanSync.count" ] do
        [ { app_ids: [ @oa.id ] }, { app_ids: "all", user_ids: [ @user.id ] }, { user_ids: "all", sync_fans: false } ].each do |data|
          change_grant(**data)
          post sync_admins_app_fans_path(@oa)
          assert_response :forbidden
        end
      end
    end
    assert_equal @user.id, @identity.reload.user_id
  end

  test "P07 revoking a previously authorized old fan URL removes both redirect and detail access" do
    path = admins_app_fan_path(@peer, @fan)
    get path
    assert_redirected_to admins_user_path(@user, app_id: @peer.id)
    change_grant(app_ids: [ @oa.id ])
    follow_redirect!
    assert_response :not_found
    get path
    assert_response :not_found
  end

  test "P07 a real queued worker rechecks revocation before using any credentials" do
    get admins_users_path(app_id: @oa.id)
    assert_select "#fan-sync"
    Sidekiq.testing!(:fake) do
      assert_difference("WechatPlatform::FanSyncWorker.jobs.size", 1) do
        2.times { post sync_admins_app_fans_path(@oa) }
      end
      @grant.destroy!
      WechatPlatform::FanSyncWorker.drain
    end
    assert_stopped
  end

  test "P07 revoke while the second profile batch is in flight: only the first batch commits" do
    ids = 101.times.map { |i| "fan-#{i}" }
    @stubs.get("/cgi-bin/user/get") do
      @requests << :page
      response_for(total: 102, count: 101, data: { openid: ids }, next_openid: "more")
    end
    @stubs.post("/cgi-bin/user/info/batchget") do |env|
      batch = JSON.parse(env.body).fetch("user_list").pluck("openid")
      @requests << batch.size
      change_grant(sync_fans: false) if batch.size == 1
      response_for(user_info_list: batch.map { |id| { openid: id, subscribe: 1, unionid: ("common" if id == ids.last) } })
    end
    run_sync
    assert_equal [ :page, 100, 1 ], @requests
    assert_equal 100, UserApp.for_app(@oa).count
    assert_not UserApp.for_app(@oa).exists?(openid: ids.last)
    assert_stopped
  end

  test "P07 revoke during the final empty page prevents bulk unsubscribe" do
    identity = UserApp.create!(app: @oa, user: @user, openid: "retain")
    existing = OfficialAccountFan.create!(user_app: identity, observed_at: 1.day.ago, subscribed: true, updated_at: 1.day.ago)
    @stubs.get("/cgi-bin/user/get") do
      change_grant(app_ids: [ @oa.id ])
      response_for(total: 0, count: 0)
    end
    run_sync
    assert existing.reload.subscribed?
    assert_stopped
  end

  test "R03 an unavailable source lookup rolls back the profile update and safely fails the sync" do
    binding = UserApp.create!(app: @oa, user: User.create!(platform: "wechat"), openid: "pending")
    @stubs.get("/cgi-bin/user/get") { response_for(total: 1, count: 1, data: { openid: [ "pending" ] }) }
    @stubs.post("/cgi-bin/user/info/batchget") do
      response_for(user_info_list: [ { openid: "pending", subscribe: 1, unionid: "common" } ])
    end
    original = User.business_reference_checks
    User.protect_business_reference("引用待核对") { raise "private lookup data" }
    assert_no_difference("User.count") { run_sync }
    run = OfficialAccountFanSync.sole
    assert_equal "failed", run.state
    assert_equal BusinessReferences::UNAVAILABLE, run.error
    assert_nil binding.reload.unionid
    assert_nil binding.official_account_fan
    assert_equal @user.id, @identity.reload.user_id
    assert_not Log.exists?(action: "wechat.fan_user_merge", status: "success")
    refute_includes Log.pluck(:details).to_json, "private lookup data"
  ensure
    User.business_reference_checks = original
  end

  private

  def change_grant(**changes)
    @grant.update!(settings: @grant.settings.merge(changes.stringify_keys))
  end

  def run_sync
    run = OfficialAccountFanSync.create!(operator: @admin, app: @oa)
    WechatPlatform::FanSyncWorker.new.perform(run.id)
  end

  def assert_stopped
    run = OfficialAccountFanSync.sole
    assert_equal "failed", run.state
    assert_match(/无权/, run.error)
    assert_equal @user.id, @identity.reload.user_id
    assert @fan.reload.subscribed?
    assert_equal [ "failed" ], Log.where(source: "job", action: "wechat.fan_sync", target_id: @oa.id).pluck(:status)
  end
end
