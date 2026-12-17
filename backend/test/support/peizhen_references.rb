module PeizhenReferences
  extend ActiveSupport::Concern

  # A real, shared PostgreSQL table for the duration of a test. A TEMP table
  # would be invisible to the second connection in R04.
  class Reference < ApplicationRecord
    self.table_name = "peizhen_test_references"
  end

  included do
    setup do
      @original_checks = [ App, User ].index_with(&:business_reference_checks)
      Reference.connection.create_table(Reference.table_name) do |t|
        t.references :app, foreign_key: { on_delete: :restrict }
        t.references :user, foreign_key: { on_delete: :restrict }
      end
      @created_table = true
      App.protect_business_reference(AppConfiguration::DELETE_REFERENCED) { |app| Reference.exists?(app_id: app.id) }
      User.protect_business_reference("已有用户业务引用") { |user| Reference.exists?(user_id: user.id) }
    end

    teardown do
      @original_checks.each { |model, checks| model.business_reference_checks = checks }
      Reference.connection.drop_table(Reference.table_name) if @created_table
    end
  end

  private

  def build_pair
    @mini = App.create!(provider: "wechat", appid: "mp-#{SecureRandom.hex(6)}")
    @official = App.create!(provider: "wechat", app_type: "official_account", appid: "oa-#{SecureRandom.hex(6)}")
    @target = User.create!(platform: "wechat", last_login_at: Time.current)
    @source = User.create!(platform: "wechat")
    @binding = UserApp.create!(app: @official, user: @source, openid: "fan", unionid: "match")
    UserApp.create!(app: @mini, user: @target, openid: "member", unionid: "match")
    @apps = [ @mini.appid, @official.appid ]
    @platform = confirm_platform!(@mini, @official)
    @sharing = Setting.create!(key: "wechat", settings: { unionid_app_groups: [ @apps ] })
  end

  def merge_source
    Wechat::FanUserMerger.merge_pure_fan!(@source, into: @target, allowed_appids: @apps, unionid: "match", reason: "historical_duplicate")
  end

  def merge_log
    Log.where(action: "wechat.fan_user_merge", target_id: @target.id, status: "success")
  end
end
