require "test_helper"

class WechatFanUserMergerTest < ActiveSupport::TestCase
  setup do
    @admin = Admin.create!(username: "merger_admin", role: "super_admin")
    @mp = App.create!(provider: "wechat", app_type: "mini_program", appid: "mp_merge_a", nickname: "门店小程序")
    @oa = App.create!(provider: "wechat", app_type: "official_account", appid: "oa_merge_a", nickname: "服务服务号")
    @oa_unshared = App.create!(provider: "wechat", app_type: "official_account", appid: "oa_unshared", nickname: "独立公众号")
    confirm_platform!(@mp, @oa, operator: @admin)
    @setting = Setting.create!(key: "wechat", settings: { "unionid_app_groups" => [ [ @mp.appid, @oa.appid ] ] })
  end

  test "audits and merges pure-fan duplicates while preserving user_no, channels, and notifications" do
    unionid = "merge-union-1"
    mp_user = User.create!(platform: "wechat", nickname: "王先生", mobile: "13800000001", mobile_verified_at: 2.days.ago, last_login_at: 1.hour.ago)
    mp_user_no = mp_user.user_no
    UserApp.create!(user: mp_user, app: @mp, openid: "mp-open-1", unionid: unionid, sign_in_count: 3, last_sign_in_at: 1.hour.ago)

    fan_user = User.create!(platform: "wechat")
    oa_identity = UserApp.create!(user: fan_user, app: @oa, openid: "oa-open-1", unionid: unionid)
    subscribed_at = 3.days.ago.change(usec: 0)
    fan = OfficialAccountFan.create!(user_app: oa_identity, subscribed: true, subscribed_at: subscribed_at, observed_at: Time.current, qr_scene: "hall_qr")
    notification = Notification.create!(
      event: "starter_confirmed", subject: mp_user, status: "sent",
      payload: {
        "target" => { "channel_type" => "wechat_official_account", "app_id" => @oa.id, "appid" => @oa.appid, "user_app_id" => oa_identity.id },
        "messages" => [ { "id" => "t1", "type" => "template", "content" => { "template_id" => "tpl-1", "data" => { "thing1" => { "value" => "测试" } } } } ]
      }
    )

    report = Wechat::FanUserMerger.audit
    assert_equal 1, report[:summary][:total_multi_user_unionids]
    assert_equal 1, report[:summary][:mergeable_unionid_count]
    assert_equal 1, report[:summary][:mergeable_fan_user_count]
    assert_equal 0, report[:summary][:conflict_count]

    dry = Wechat::FanUserMerger.apply!(dry_run: true, actor: @admin)
    assert_empty dry[:applied_merges]
    assert User.exists?(fan_user.id)

    applied = Wechat::FanUserMerger.apply!(dry_run: false, actor: @admin)
    assert_equal 1, applied[:applied_merges].size
    assert_equal 0, applied[:summary][:total_multi_user_unionids]
    assert_nil User.find_by(id: fan_user.id)

    assert_equal mp_user_no, mp_user.reload.user_no
    assert_equal mp_user.id, oa_identity.reload.user_id
    assert_equal fan.id, oa_identity.official_account_fan.id
    assert_equal "hall_qr", oa_identity.official_account_fan.qr_scene
    assert_equal subscribed_at, oa_identity.official_account_fan.subscribed_at
    assert_equal oa_identity.id, notification.reload.payload.dig("target", "user_app_id")
    assert_equal "oa-open-1", UserApp.for_app(@oa).find(notification.payload.dig("target", "user_app_id")).openid
    assert Log.exists?(action: "wechat.fan_user_merge", target_type: "User", target_id: mp_user.id)

    # Idempotent when run again
    rerun = Wechat::FanUserMerger.apply!(dry_run: false, actor: @admin)
    assert_empty rerun[:applied_merges]
    assert_equal 0, rerun[:summary][:total_multi_user_unionids]
  end

  test "rechecks both bindings and the fan profile before acting on an earlier match" do
    target = User.create!(platform: "wechat", last_login_at: Time.current)
    source = User.create!(platform: "wechat")
    mini = UserApp.create!(user: target, app: @mp, openid: "mini-recheck", unionid: "original")
    fan = UserApp.create!(user: source, app: @oa, openid: "fan-recheck", unionid: "original")
    options = { into: target, allowed_appids: [ @mp.appid, @oa.appid ], unionid: "original", reason: "historical_duplicate" }
    assert_equal 1, Wechat::FanUserMerger.audit[:mergeable].size

    mini.update!(unionid: "changed")
    assert_nil Wechat::FanUserMerger.merge_pure_fan!(source, **options)
    mini.update!(unionid: "original")
    fan.update!(unionid: nil)
    assert_nil Wechat::FanUserMerger.merge_pure_fan!(source, **options)
    fan.update!(unionid: "original")
    User.find(source.id).update!(nickname: "保留资料")
    assert_nil Wechat::FanUserMerger.merge_pure_fan!(source, **options)
    assert_equal source.id, fan.reload.user_id
    assert_equal "保留资料", source.reload.nickname
  end

  test "unverified platform membership prevents matching, historical and direct merge" do
    target = User.create!(platform: "wechat", last_login_at: Time.current)
    source = User.create!(platform: "wechat")
    UserApp.create!(app: @mp, user: target, openid: "mini", unionid: "same")
    fan = UserApp.create!(app: @oa, user: source, openid: "oa", unionid: "same")
    group = [ @mp.appid, @oa.appid ]
    assert_equal 1, Wechat::FanUserMerger.audit[:mergeable].size
    @oa.update!(open_platform_account: nil)
    assert_empty Wechat::UserIdentity.find_shared_users(@mp, group, "same")
    assert_empty Wechat::FanUserMerger.apply!(dry_run: false)[:applied_merges]
    assert_nil Wechat::FanUserMerger.merge_pure_fan!(source, into: target, allowed_appids: group,
      unionid: "same", reason: "historical_duplicate")
    assert_equal source.id, fan.reload.user_id
    assert User.exists?(source.id)
  end

  test "preserves conflict pairs with explicit reasons and leaves all records untouched" do
    # 1. Multiple target users (both have business records)
    u_both_1 = User.create!(platform: "wechat", last_login_at: 1.day.ago)
    UserApp.create!(user: u_both_1, app: @mp, openid: "both-mp-1", unionid: "conflict-both", sign_in_count: 1)
    u_both_2 = User.create!(platform: "wechat")
    ua_both_2 = UserApp.create!(user: u_both_2, app: @oa, openid: "both-oa-2", unionid: "conflict-both")
    u_both_2.update!(mobile: "10000000002")

    # 2. Sharing not allowed (unshared OA)
    u_unshared_1 = User.create!(platform: "wechat", last_login_at: 1.day.ago)
    UserApp.create!(user: u_unshared_1, app: @mp, openid: "unshared-mp", unionid: "conflict-unshared", sign_in_count: 1)
    u_unshared_2 = User.create!(platform: "wechat")
    UserApp.create!(user: u_unshared_2, app: @oa_unshared, openid: "unshared-oa", unionid: "conflict-unshared")

    # 3. Disabled fan user treated as non-pure conflict
    u_disabled_1 = User.create!(platform: "wechat", last_login_at: 1.day.ago)
    UserApp.create!(user: u_disabled_1, app: @mp, openid: "dis-mp", unionid: "conflict-disabled", sign_in_count: 1)
    u_disabled_2 = User.create!(platform: "wechat", status: "disabled")
    UserApp.create!(user: u_disabled_2, app: @oa, openid: "dis-oa", unionid: "conflict-disabled")

    # 4. Duplicate app binding (target already has another openid in @oa)
    u_dup_1 = User.create!(platform: "wechat", last_login_at: 1.day.ago)
    UserApp.create!(user: u_dup_1, app: @mp, openid: "dup-mp", unionid: "conflict-dup", sign_in_count: 1)
    UserApp.create!(user: u_dup_1, app: @oa, openid: "dup-oa-existing")
    u_dup_2 = User.create!(platform: "wechat")
    UserApp.create!(user: u_dup_2, app: @oa, openid: "dup-oa-new", unionid: "conflict-dup")

    # 5. Open platform mismatch
    mp_op = App.create!(provider: "wechat", app_type: "mini_program", appid: "mp_op_1", open_platform_account: OpenPlatformAccount.create!(open_appid: "wxop1", name: "OP1", created_via_app: @mp, operator: @admin))
    oa_op = App.create!(provider: "wechat", app_type: "official_account", appid: "oa_op_2", open_platform_account: OpenPlatformAccount.create!(open_appid: "wxop2", name: "OP2", created_via_app: @oa, operator: @admin))
    @setting.update!(settings: { "unionid_app_groups" => [ [ @mp.appid, @oa.appid ], [ mp_op.appid, oa_op.appid ] ] })
    u_op_1 = User.create!(platform: "wechat", last_login_at: 1.day.ago)
    UserApp.create!(user: u_op_1, app: mp_op, openid: "op-mp", unionid: "conflict-op", sign_in_count: 1)
    u_op_2 = User.create!(platform: "wechat")
    UserApp.create!(user: u_op_2, app: oa_op, openid: "op-oa", unionid: "conflict-op")

    result = Wechat::FanUserMerger.apply!(dry_run: false, actor: @admin)
    assert_empty result[:applied_merges]
    assert_equal 0, result[:summary][:mergeable_unionid_count]
    assert_equal 5, result[:summary][:conflict_count]
    assert_equal(
      {
        "multiple_target_users" => 2,
        "sharing_not_allowed" => 1,
        "duplicate_app_binding" => 1,
        "open_platform_mismatch" => 1
      },
      result[:summary][:conflict_reasons]
    )
    assert User.exists?(u_both_2.id)
    assert User.exists?(u_unshared_2.id)
    assert User.exists?(u_disabled_2.id)
    assert User.exists?(u_dup_2.id)
    assert User.exists?(u_op_2.id)
    assert_equal u_both_2.id, ua_both_2.reload.user_id
  end
end
