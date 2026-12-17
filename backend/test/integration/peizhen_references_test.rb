require "test_helper"
require_relative "../support/peizhen_references"

class PeizhenReferencesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include PeizhenReferences

  setup { sign_in create_authorized_admin!(username: "reference_admin") }

  test "R01 empty, built-in, project and combined history protect only the referenced apps" do
    [ :empty, :identity, :project, :both ].each do |kind|
      app = App.create!(provider: "wechat", appid: "history_#{kind}", status: "active")
      if kind.in?(%i[identity both])
        binding = UserApp.create!(app: app, user: User.create!(platform: "wechat"), openid: "member")
      end
      reference = Reference.create!(app_id: app.id) if kind.in?(%i[project both])
      delete admins_app_path(app)
      history = Log.where(action: "app.destroy", target_id: app.id)
      if kind == :empty
        assert_response :see_other
        assert_not App.exists?(app.id)
        assert_equal "success", history.sole.status
        delete admins_app_path(app)
        assert_response :not_found
        assert_equal 1, history.count
      else
        assert_redirected_to admins_app_path(app)
        expected = kind == :project ? AppConfiguration::DELETE_REFERENCED : App::DELETION_REASONS[:users]
        assert_equal expected, flash[:alert]
        assert_equal "failed", history.sole.status
        assert_equal expected, history.sole.details["reason"]
        assert_equal "active", app.reload.status
        patch disable_admins_app_path(app), params: { app: { revision: AppConfiguration.new(app).disable_revision } }
        assert_response :see_other
        assert_equal "disabled", app.reload.status
        assert_equal app.id, reference.reload.app_id if reference
        assert_equal app, binding.reload.app if binding
        assert_equal 1, Log.where(action: "app.update", target_id: app.id, status: "success").count
      end
    end
  end

  test "R02 only the removed account must be clear and a repeat cannot duplicate the success audit" do
    build_pair
    Reference.create!(user_id: @target.id)
    assert Wechat::FanUserMerger.pure_fan_user?(@source, allowed_appids: @apps)
    assert_equal @target, merge_source
    assert_nil merge_source
    assert_equal @target.id, @binding.reload.user_id
    assert_not User.exists?(@source.id)
    assert_equal @source.id, merge_log.sole.details.fetch("merged_user_id")
    assert_equal @target.id, Reference.sole.user_id
  end

  test "R02 newly committed source reference overrides an earlier clearance" do
    build_pair
    assert Wechat::FanUserMerger.pure_fan_user?(@source, allowed_appids: @apps)
    Reference.create!(user_id: @source.id)
    assert_nil merge_source
    assert_equal @source.id, @binding.reload.user_id
    assert_equal @source.id, Reference.sole.user_id
    assert User.exists?(@source.id)
    assert_empty merge_log
  end

  test "R02 a failed success audit rolls the deletion and moved binding back" do
    build_pair
    Log.connection.add_check_constraint(:logs, "action <> 'wechat.fan_user_merge' OR status <> 'success'", name: "reject_merge_audit")
    assert_raises(ActiveRecord::StatementInvalid) { merge_source }
    assert_equal @source.id, @binding.reload.user_id
    assert User.exists?(@source.id)
    assert_empty merge_log
  end

  test "R03 unknown and failed app lookups cannot leak exception details or reuse a stale denial" do
    app = App.create!(provider: "wechat", appid: "lookup")
    state = :unknown
    App.protect_business_reference(AppConfiguration::DELETE_REFERENCED) do
      raise "sensitive internal data" if state == :failed
      false if state == :clear
    end
    [ :unknown, :failed ].each do |value|
      state = value
      delete admins_app_path(app)
      assert_redirected_to admins_app_path(app)
      assert_predicate flash[:alert], :present?
      follow_redirect!
      assert_response :ok
      assert_not_includes response.body, "sensitive internal data"
      assert App.exists?(app.id)
      assert_not Log.exists?(action: "app.destroy", target_id: app.id, status: "success")
    end
    history = Log.where(action: "app.destroy", target_id: app.id)
    assert_equal 2, history.where(status: "failed").count
    assert_not_includes history.pluck(:details).to_json, "sensitive internal data"
    state = :clear
    delete admins_app_path(app)
    assert_not App.exists?(app.id)
    assert_equal 1, history.where(status: "success").count
  end

  test "R03 check again on destroy after moving the binding, and sanitize a lookup failure" do
    build_pair
    calls = 0
    User.protect_business_reference("引用待核对") do
      calls += 1
      raise "sensitive internal data" if calls == 3
      false
    end
    error = assert_raises(RuntimeError) { merge_source }
    assert_not_includes error.message, "sensitive internal data"
    assert_equal 3, calls
    assert User.exists?(@source.id)
    assert_equal @source.id, @binding.reload.user_id
    assert_empty merge_log
    assert_equal @target, merge_source
    assert_equal 1, merge_log.count
  end
end
