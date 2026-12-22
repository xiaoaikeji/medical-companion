module Marketing
  class Error < StandardError; end
  class Denied < Error; end
  class Pending < Error; end
  KINDS = { "coupon" => "优惠券", "plan" => "套餐" }.freeze
  ACTIONS = { "configure" => "设置", "manage" => "维护", "issue" => "发放", "replace" => "补发",
    "extend" => "延期", "refund" => "退款", "redeem" => "核销", "gift" => "转赠" }.freeze
  class << self
    attr_accessor :coupons, :plans, :checkout

    def policy(kind) = { "coupon" => coupons, "plan" => plans, "checkout" => checkout }[kind]
    def enabled?(kind) = policy(kind).present?
    def label(kind) = policy(kind).respond_to?(:label) ? policy(kind).label : KINDS.fetch(kind)

    def access(kind, admin, scope = Admins::UserAccess.new(admin))
      return [] unless enabled?(kind) && admin&.enabled?

      Array(policy(kind).permissions(admin, scope))
    end

    def authorize!(kind, actor, permission, ids = [])
      raise Denied unless actor&.persisted? && enabled?(kind)
      admin = Admin.lock.find(actor.id)
      policy(kind).lock_grant(admin) if policy(kind).respond_to?(:lock_grant)
      scope = Admins::UserAccess.new(admin)
      rights = access(kind, admin, scope)
      raise Denied unless rights.include?(permission)
      raise Denied if permission.in?(%i[manage issue]) && !rights.include?(:offers)
      if ids.any?
        raise Denied unless rights.include?(:records) && scope.users.where(id: ids).count == ids.uniq.size
      end
      admin
    end

    def log_scope(kind, admin, scope)
      rights = access(kind, admin, scope)
      return Log.none unless rights.intersect?(%i[own_logs all_logs])

      rows = Log.where(source: "admin", category: kind, actor_type: "Admin")
      rows = rows.where(actor_id: admin.id) unless rights.include?(:all_logs)
      visible = Log.none
      if rights.include?(:configure)
        visible = visible.or(rows.where(action: "#{kind}.configure", target_type: "Setting", target_id: Setting.where(key: "marketing_#{kind}").select(:id)))
      end
      if rights.include?(:offers)
        visible = visible.or(rows.where(action: "#{kind}.manage", target_type: "MarketingOffer", target_id: MarketingOffer.where(kind: kind).select(:id)))
      end
      if rights.include?(:records)
        visible = visible.or(rows.where(target_type: "User", target_id: scope.users.select(:id), action: ACTIONS.keys.map { |k| "#{kind}.#{k}" }))
      end
      visible
    end

    def reason!(value)
      raise Error, "请填写原因，最多 300 字" unless value.is_a?(String) && value.strip.size.between?(1, 300)
      value.strip
    end

    def positive!(value)
      raise Error, "请输入正整数" unless value.is_a?(Integer) && value.between?(1, 2_147_483_647)
      value
    end

    # Business entry points are server-only. A caller supplies verified identities,
    # never browser-provided settlement facts. Event replay also checks the owner.
    def run(kind, action, user:, number:, app: nil, actor: nil, permission: nil, reason: nil, others: [], reviewer: nil, active: true, **input)
      raise Denied unless enabled?(kind) && user.persisted?
      raise Error, "请核对业务编号" unless number.is_a?(String) && number.match?(/\A[a-zA-Z0-9_.-]{1,96}\z/)
      raise Denied if actor && !permission
      ids = [ user.id, *others ].uniq.sort
      ApplicationRecord.transaction(requires_new: true) do
        if reviewer
          Admin.where(id: [ actor&.id, reviewer.id ].compact).order(:id).lock.load
          Memberships.authorize!(reviewer, :review, user)
          input[:reviewer] = reviewer.id
        end
        if actor
          actor = authorize!(kind, actor, permission, ids)
          input[:reason] = reason!(reason)
        end
        origin = App.lock.find(app.id) if app
        if origin && actor && !Admins::UserAccess.new(actor).apps.exists?(origin.id)
          raise Denied
        end
        Memberships::Rules.current(lock: true) if Memberships.enabled?
        users = User.where(id: ids).order(:id).lock.to_a
        raise Denied if users.size != ids.size
        attrs = { kind: kind, action: action, number: number }
        expected = { "user_id" => user.id, "app_id" => origin&.id, "actor_id" => actor&.id, "facts" => input.as_json }
        if (event = MarketingEvent.find_by(attrs))
          raise Error, "编号已用于不同业务" unless event.attributes.slice(*expected.keys) == expected
          next event
        end
        raise Denied if active && users.any? { |u| u.status != "active" }
        if origin && (!origin.accessible? || !UserApp.for_app(origin).exists?(user_id: user.id, status: "active"))
          raise Denied
        end
        authorize!(kind, actor, permission, ids) if actor
        result = yield
        event = MarketingEvent.create!(attrs.merge(expected).merge(result))
        if actor
          details = { reason: input[:reason], number: number, event_id: event.id, record_id: event.coupon_id || event.pass_card_id, operation: action }
          details.merge!(event.result.slice("before", "after")) if action == "extend"
          Log.record!(actor: actor, target: user, category: kind, action: "#{kind}.#{permission}", details: details)
        end
        event
      end
    rescue ActiveRecord::RecordNotUnique
      raise Error, "业务编号已使用，请按原请求重试"
    end
  end
end
