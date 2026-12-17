module Admins
  # Each row belongs to a database admin ID. Nothing in the request or in
  # editable appearance preferences participates in authorization.
  class PeizhenUserPolicy
    FIELDS = %w[mobile profile identifiers visits].freeze
    KEYS = %w[role app_ids user_ids fields sync_fans].freeze
    DENIED = { app_ids: [], user_ids: [], statistics: false }.freeze

    def self.call(admin)
      return DENIED unless admin.persisted? && admin.enabled?

      data = Setting.where(key: "admin_user_access:#{admin.id}").pick(:settings)
      return DENIED unless data.is_a?(Hash) && (data.keys - KEYS).empty? && data["role"] == admin.role

      apps = scope(data["app_ids"])
      users = scope(data["user_ids"])
      fields = data.fetch("fields", [])
      sync = data.fetch("sync_fans", false)
      return DENIED unless apps.present? && users.present?
      return DENIED unless fields.is_a?(Array) && (fields - FIELDS).empty? && [ true, false ].include?(sync)
      return DENIED unless apps == :all || App.wechat_accounts.where(id: apps).count == apps.size

      { app_ids: apps, user_ids: users, fields: fields.map(&:to_sym), mask_mobile: true,
        statistics: admin.role.in?(%w[operator super_admin]), sync_fans: sync }
    rescue ActiveRecord::ActiveRecordError
      Rails.logger.warn("后台用户授权读取失败，已拒绝访问")
      DENIED
    end

    def self.scope(value)
      return :all if value == "all"
      return unless value.is_a?(Array) && value.all? { |id| id.is_a?(Integer) && id.between?(1, 2**63 - 1) }

      value.uniq
    end
    private_class_method :scope
  end
end
