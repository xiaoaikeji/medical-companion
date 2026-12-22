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

  scope :available, -> { where(enabled: true).order(:sort, :id) }
end
