module Points
  class Error < StandardError; end
  class Denied < Error; end
  class Conflict < Error; end
  class Mismatch < Error; end
  class Pending < Error; end

  MAX = 2_147_483_647
  KINDS = { "grant" => "发放", "manual_add" => "人工增加", "manual_sub" => "人工扣减",
    "return" => "返还", "revoke" => "追回", "expire" => "到期", "spend" => "抵扣",
    "hold" => "冻结", "release" => "解冻", "waive" => "注销放弃" }.freeze

  class << self
    attr_accessor :policy

    def enabled? = !policy.nil?
    def label = policy.label
    def unit = policy.respond_to?(:unit) ? policy.unit : label
    def source_name(source) = policy.respond_to?(:source_name) ? policy.source_name(source) : source
    def title(kind) = policy.titles.fetch(kind) { KINDS.fetch(kind) }

    def access(admin, scope = Admins::UserAccess.new(admin))
      return [] unless enabled? && admin&.enabled?

      rights = Array(policy.permissions(admin, scope)).dup
      unless policy.respond_to?(:separate_permissions?) && policy.separate_permissions?
        rights |= %i[accounts flows] if rights.include?(:read)
        rights |= [ :correct ] if rights.include?(:adjust)
      end
      rights
    end

    def allowed?(admin, scope, action, user)
      rights = access(admin, scope)
      rights.include?(:read) && rights.include?(action) && scope.users.exists?(user.id)
    end

    # Always reload the author and lock the project's authorization source before the account.
    def authorize!(actor, action, user = nil)
      raise Denied unless enabled? && actor&.persisted?

      actor = Admin.lock.find(actor.id)
      policy.lock_grant(actor) if policy.respond_to?(:lock_grant)
      scope = Admins::UserAccess.new(actor)
      permitted = user ? allowed?(actor, scope, action, user) : access(actor, scope).include?(action)
      raise Denied unless permitted

      actor
    end

    def log_scope(admin, scope)
      rights = access(admin, scope)
      return Log.none unless rights.intersect?(%i[own_logs all_logs])

      events = Log.where(source: "admin", category: "points", actor_type: "Admin")
      events = events.where(actor_id: admin.id) unless rights.include?(:all_logs)
      changes = events.where(action: "points.adjust", target_type: "User", target_id: scope.users.select(:id))
      changes = Log.none unless rights.include?(:read)
      return changes unless rights.include?(:configure)

      changes.or(events.where(action: "points.configure", target_type: "Setting", target_id: Setting.where(key: "points").select(:id)))
    end
  end
end
