class Skill < ApplicationRecord
  KINDS = { 1 => "技能", 2 => "资质" }.freeze
  has_many :service_skills, dependent: :restrict_with_error
  validates :kind, inclusion: { in: KINDS.keys }
  validates :name, presence: true, uniqueness: { scope: :kind }, length: { maximum: 100 }
  validate do
    errors.add(:kind, "请保留原类型") if persisted? && will_save_change_to_kind?
    unless rules.is_a?(Hash) && rules.slice("review_required", "proof_required", "expiry_required").values.all? { |v| [ true, false ].include?(v) }
      errors.add(:rules, "请核对审核、证明和有效期要求")
    end
  end

  CHECKS = { "review_required" => "需要审核", "proof_required" => "需要证明材料", "expiry_required" => "需要填写有效期" }.freeze
  validates :sort, numericality: { only_integer: true, in: -2_147_483_648..2_147_483_647 }
  validates :note, length: { maximum: 300 }

  def revision = updated_at&.iso8601(6).to_s
  def requirements = CHECKS.filter_map { |key, label| label.delete_prefix("需要") if rules[key] }.join("、").presence || "无额外要求"

  def change!(actor, input)
    Skill.transaction(requires_new: true) do
      admin = Admin.lock.find(actor.id)
      PeizhenCatalog.lock_grant(admin)
      raise Catalog::Denied unless Catalog.access(admin, "service").include?(:manage)
      Category.synchronize!
      lock! if persisted?
      raise Catalog::Error, "内容已变化，请刷新核对" unless input[:revision] == revision
      reason = input[:reason].to_s.strip
      raise Catalog::Error, "请输入 1 至 300 字操作原因" unless reason.length.between?(1, 300)
      raise Catalog::Error, "请选择类型" unless input[:kind].in?(%w[1 2])
      raise Catalog::Error, "请核对启用状态和认定要求" unless [ "enabled", *CHECKS.keys ].all? { |key| input[key].in?(%w[0 1]) }
      before = persisted? ? audit_fields : {}
      self.rules = rules.merge(CHECKS.keys.index_with { |key| input[key] == "1" })
      assign_attributes(input.slice(:kind, :sort, :note, :enabled))
      self.name = input[:name].to_s.strip
      save!
      Log.record!(actor: admin, category: "catalog", action: "skill.save", target: self,
        details: { reason: reason, before: before, after: audit_fields, effective_at: revision })
    end
  end

  def audit_fields
    attributes.slice("name", "sort", "note", "enabled").merge("kind" => KINDS[kind], "checks" => requirements)
  end

  scope :available, -> { where(enabled: true).order(:sort, :id) }
end
