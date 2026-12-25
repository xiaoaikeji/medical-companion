module Memberships
  class Error < StandardError; end
  class Denied < Error; end
  class Conflict < Error; end

  class << self
    attr_accessor :policy

    def business_name = policy.respond_to?(:business_name) ? policy.business_name : "业务"
    def enabled? = policy.present?
    def label = policy.label
    def access(admin, scope)
      return [] unless enabled? && admin&.enabled?

      rights = Array(policy.permissions(admin, scope)).dup
      unless policy.respond_to?(:separate_permissions?) && policy.separate_permissions?
        rights |= [ :roster ] if rights.include?(:read)
        rights |= %i[levels manage_levels] if rights.include?(:configure)
      end
      rights
    end

    def allowed?(admin, scope, action, user = nil)
      rights = access(admin, scope)
      rights.include?(action) && (!user || (rights.include?(:read) && scope.users.exists?(user.id)))
    end

    def authorize!(actor, action, user = nil)
      raise Denied unless enabled? && actor&.persisted?

      actor = Admin.lock.find(actor.id)
      policy.lock_grant(actor) if policy.respond_to?(:lock_grant)
      raise Denied unless allowed?(actor, Admins::UserAccess.new(actor), action, user)

      actor
    end

    def log_actions(admin, scope)
      return {} unless enabled?

      rights = access(admin, scope)
      actions = {}
      actions["membership.configure"] = "修改#{label}设置" if rights.include?(:configure) || rights.include?(:manage_levels)
      actions["membership.gift"] = "赠送#{label}等级" if rights.include?(:gift)
      actions["membership.fee"] = "办理会费售后" if policy == PeizhenMemberships && rights.include?(:review)
      actions["membership.review"] = "复核#{label}资格" if rights.include?(:review)
      actions
    end

    def log_scope(admin, scope)
      actions = log_actions(admin, scope)
      return Log.none if actions.empty?

      rows = Log.where(category: "membership", source: "admin", actor_type: "Admin", action: actions.keys)
      rows = rows.where(actor_id: admin.id) unless access(admin, scope).include?(:all_logs)
      settings = rows.where(action: "membership.configure", target_type: "Setting", target_id: Setting.where(key: "membership").select(:id))
      rights = access(admin, scope)
      settings = settings.where("details -> 'level_change' IS NULL") unless rights.include?(:manage_levels)
      settings = settings.where("details -> 'level_change' IS NOT NULL") unless rights.include?(:configure)
      return settings unless rights.include?(:read)

      settings.or(rows.where.not(action: "membership.configure").where(target_type: "User", target_id: scope.users.select(:id)))
    end

    def number!(value)
      raise Error, "请核对业务编号" unless value.is_a?(String) && value.match?(/\A[a-zA-Z0-9_.-]{1,100}\z/)

      value
    end

    def reason!(value)
      raise Error, "请填写原因，最多 300 字" unless value.is_a?(String) && value.strip.size.between?(1, 300)

      value.strip
    end
  end
end
