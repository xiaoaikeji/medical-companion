require "test_helper"

class BusinessReferencesTest < ActiveSupport::TestCase
  setup do
    @checks = [ App, User ].to_h { |model| [ model, model.business_reference_checks ] }
    @app = App.create!(provider: "wechat", appid: "reference_mp")
    @user = User.create!(platform: "wechat")
  end

  teardown { @checks.each { |model, checks| model.business_reference_checks = checks } }

  test "a reference blocks destruction but not disabling; an empty application remains removable" do
    App.protect_business_reference("已有测试引用") { |record| record.id == @app.id }
    assert_not @app.destroy
    assert_includes @app.errors[:base], "已有测试引用"
    assert @app.reload.update!(status: "disabled")
    empty = App.create!(provider: "wechat", appid: "unreferenced")
    assert empty.destroy
    assert App.exists?(@app.id)
    User.protect_business_reference("已有用户引用") { |record| record.id == @user.id }
    assert @user.business_history?
    assert_not @user.destroy
    assert @user.reload.update!(status: "disabled")
    assert User.exists?(@user.id)
  end

  test "no positive clearance from a failed or ambiguous lookup" do
    User.protect_business_reference("未知") { |_user| nil }
    assert_not @user.destroy
    App.protect_business_reference("异常") { |_app| raise "unavailable" }
    assert_raises(RuntimeError) { @app.destroy! }
    assert App.exists?(@app.id)
    assert User.exists?(@user.id)
  end

  test "stale source eligibility is rechecked under the merge lock" do
    target, identity, options = merge_case
    assert Wechat::FanUserMerger.pure_fan_user?(@user, allowed_appids: options[:allowed_appids])
    User.protect_business_reference("测试引用") { |record| record.id == @user.id }
    assert_not Wechat::FanUserMerger.pure_fan_user?(@user, allowed_appids: options[:allowed_appids])
    assert_nil Wechat::FanUserMerger.merge_pure_fan!(@user, into: target, **options)
    assert_equal @user.id, identity.reload.user_id
    assert User.exists?(@user.id)
  end

  test "a late reference rolls the reassignment and audit back together" do
    target, identity, options = merge_case
    User.protect_business_reference("延迟引用") { |record| record.id == @user.id && !record.user_apps.exists? }
    assert_no_difference("Log.count") do
      assert_raises(ActiveRecord::RecordNotDestroyed) do
        Wechat::FanUserMerger.merge_pure_fan!(@user, into: target, **options)
      end
    end
    assert_equal @user.id, identity.reload.user_id
    assert User.exists?(@user.id)
  end

  private

  def merge_case
    official = App.create!(provider: "wechat", appid: "reference_oa", app_type: "official_account")
    confirm_platform!(@app, official)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ [ @app.appid, official.appid ] ] })
    target = User.create!(platform: "wechat", last_login_at: Time.current)
    identity = UserApp.create!(app: official, user: @user, openid: "fan", unionid: "reference")
    UserApp.create!(app: @app, user: target, openid: "target", unionid: "reference")
    [ target, identity, { allowed_appids: [ official.appid, @app.appid ], unionid: "reference", reason: "test" } ]
  end
end
