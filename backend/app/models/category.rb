class Category < ApplicationRecord
  include BusinessReferences
  protect_business_reference("在用营销配置") do |category|
    MarketingOffer.where(enabled: true).where("category_id = ? OR terms ->> 'category_id' = ?", category.id, category.id.to_s).exists?
  end
  belongs_to :parent, class_name: "Category", optional: true
  has_many :children, class_name: "Category", foreign_key: :parent_id, dependent: :restrict_with_error
  has_one_attached :image
  STATES = { "active" => "启用", "disabled" => "停用", "archived" => "归档" }.freeze
  validates :state, inclusion: { in: STATES.keys }
  validates :name, presence: true, length: { maximum: 80 }
  validates :sort_order, numericality: { only_integer: true, in: (-2**31)...(2**31) }
  validates :description, length: { maximum: 500 }
  normalizes :note, with: ->(value) { value.strip.presence }
  validates :note, length: { maximum: 300 }
  validate :valid_structure
  before_destroy { throw :abort }

  def active? = state == "active"

  # All writers take the same transaction-scoped tree lock before reading
  # ancestors. Reference writers take the shared side before resolving options.
  def self.synchronize!(shared: false)
    fn = shared ? "pg_advisory_xact_lock_shared" : "pg_advisory_xact_lock"
    connection.execute("SELECT #{fn}(672921, 1)")
  end

  private

  def valid_structure
    unless Catalog.kinds.key?(kind) && !(persisted? && will_save_change_to_kind?)
      errors.add(:kind, "用途不可用或已变化")
      return
    end
    errors.add(:state, "归档分类须先恢复为停用，再手动启用") if state_in_database == "archived" && active?
    errors.add(:position, "请选择已配置的展示位置") if position.present? && !Catalog.positions(kind).include?(position)

    Category.synchronize! if self.class.connection.transaction_open?
    if persisted? && (will_save_change_to_parent_id? || (will_save_change_to_state? && !active?))
      errors.add(:base, "仍有下级，请先调整下级归属") if children.exists?
      errors.add(:base, "仍有业务引用，请先迁移在用项目或方案") if business_reference_reason || Catalog.referenced?(self)
    end
    return unless parent_id

    ancestor = Category.find_by(id: parent_id, kind: kind)
    visited = Set.new([ id ])
    while ancestor && visited.add?(ancestor.id)
      break unless ancestor.active?
      return unless ancestor.parent_id

      ancestor = Category.find_by(id: ancestor.parent_id, kind: kind)
    end
    errors.add(:parent_id, "请选择同用途的启用分类，不能指向本级或下级")
  end
end
