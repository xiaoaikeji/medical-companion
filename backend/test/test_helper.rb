ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Each parallel database can generate the same blob key for identical input.
    parallelize_setup do |worker|
      ActiveStorage::Blob.services
      configs = Rails.application.config.active_storage.service_configurations
      configs.fetch("test")["root"] = Rails.root.join("tmp", "storage-#{worker}")
      registry = ActiveStorage::Service::Registry.new(configs)
      ActiveStorage::Blob.services = registry
      ActiveStorage::Blob.service = registry.fetch(:test)
    end

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    def confirm_platform!(*apps, operator: nil)
      operator ||= Admin.create!(username: "platform_#{SecureRandom.hex(6)}", role: "super_admin")
      platform = OpenPlatformAccount.create!(operator: operator, created_via_app: apps.first,
        name: "测试开放平台", open_appid: "wx#{SecureRandom.hex(8)}")
      apps.each { |app| app.update!(open_platform_account: platform) }
      platform
    end

    # Exercise the real project policy. Test users have no implicit grant.
    def create_authorized_admin!(username:, role: "super_admin", sync_fans: false)
      admin = Admin.create!(username: username, role: role)
      Setting.create!(key: "admin_user_access:#{admin.id}",
        settings: { role: role, app_ids: "all", user_ids: "all", sync_fans: sync_fans })
      admin
    end
  end
end

Notifications::EventCatalog.register("activity_start", label: "活动开始提醒", fields: {
    activity_name: { label: "活动名称", type: "text", example: "周末活动" },
    starts_at: { label: "开始时间", type: "time", example: "2026-11-28 14:00" }
  })
