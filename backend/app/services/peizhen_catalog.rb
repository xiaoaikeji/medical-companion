module PeizhenCatalog
  module_function

  def kinds = { "service" => "服务", "plan" => "套餐" }
  def kind = "service"
  def label = "服务"
  def positions(kind) = %w[首页]
  def referenced?(id) = Service.exists?(category_id: id, deleted_at: nil)
  def lock_grant(admin) = PeizhenMemberships.lock_grant(admin)

  def allowed?(admin, scope)
    admin.enabled? && (scope.global? || (scope.all_users_in_scope? && admin.role.in?(%w[operator customer_service]) &&
      scope.apps.wechat_mini_programs.exists?(status: "active")))
  end

  def permissions(admin, scope, kind)
    return [] unless allowed?(admin, scope)
    return %i[read] unless Directory::Change.manage?(scope, admin)

    [ :read, :manage, :select, scope.global_admin? ? :all_logs : :own_logs ]
  end

  def items(admin)
    Service.for_sale.order(:sort, :id).map do |row|
      Catalog::Item.new(row.code, "#{row.name} · #{row.duration} 分钟 · #{row.yuan} 元", row.category_id, true)
    end
  end

  # Match exact immutable codes only. Never mutate a historical membership definition.
  def legacy_codes
    return [] unless Memberships.enabled?

    Memberships::Rules.current.levels.flat_map { |l| Array(l["services"]) + l.fetch("overrides", {}).keys }.uniq
  end

  def unresolved = legacy_codes - Service.pluck(:code)
end
