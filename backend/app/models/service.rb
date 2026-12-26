class Service < ApplicationRecord
  belongs_to :category
  has_one_attached :image
  has_many :service_skills, dependent: :restrict_with_error
  attr_writer :pending_requirements

  def requirements = @pending_requirements || ServiceSkill.groups(self)

  LOCATIONS = { "hospital" => "到院", "home" => "上门" }.freeze
  STATES = { "selling" => "正常销售", "closed" => "已停售", "paused" => "暂停服务", "archived" => "已归档" }.freeze
  FLAGS = %w[requires_presence no_skill_required manual_approval_required emergency_contact_required feedback_required].freeze
  FIELDS = %w[name category_id price original_price location_type duration enabled sort recommend deleted_at details rules note code].freeze
  scope :supplying, -> { where(enabled: true, deleted_at: nil) }
  scope :for_sale, -> { supplying.where("rules->>'sale_closed' IS DISTINCT FROM 'true'") }

  before_validation(on: :create) { self.code ||= "SV-#{SecureRandom.hex(6).upcase}" }
  before_destroy { throw :abort }
  validates :name, presence: true, length: { maximum: 100 }
  validates :code, format: { with: /\A[a-zA-Z0-9_.-]{1,100}\z/ }, uniqueness: true
  validates :location_type, inclusion: { in: LOCATIONS.keys }
  validates :price, numericality: { only_integer: true, in: 1..9_999_999_999 }
  validates :original_price, numericality: { only_integer: true, in: 1..9_999_999_999 }, allow_nil: true
  validates :duration, numericality: { only_integer: true, in: 1..2_147_483_647 }, allow_nil: true
  validates :sort, numericality: { only_integer: true, in: -2_147_483_648..2_147_483_647 }
  validate :check_rules

  def state
    return "archived" if deleted_at
    return "paused" unless enabled?

    rules["sale_closed"] ? "closed" : "selling"
  end

  def yuan(value = price) = Yuan.format(value, unit: false)
  def points_rule = Points::Settings.current.effective.merge(rules.fetch("points", {}))

  def bookable!(redemption: false)
    raise Catalog::Error, "服务已暂停" unless enabled? && deleted_at.nil? && duration&.positive?
    raise Catalog::Error, "该服务已停售" if !redemption && rules["sale_closed"]
    unless rules["no_skill_required"]
      groups = requirements
      enabled_ids = Skill.where(id: groups.flatten, enabled: true).pluck(:id)
      raise Catalog::Error, "请核对服务所需技能和资质" if groups.empty? || groups.any? { |g| !g.intersect?(enabled_ids) }
    end
    raise Catalog::Error, "服务分类不可用" unless Catalog.tree("service").ancestors(category_id).all?(&:active?)

    true
  end

  def level_rules
    return [] unless Memberships.enabled?

    Memberships::Rules.current.levels.select do |l|
      l.fetch("overrides", {}).key?(code) || l["services"].blank? || l["services"].include?(code)
    end
  end

  def offers
    path = Catalog.tree("service").ancestors(category_id).map(&:id)
    MarketingOffer.where(enabled: true).select do |o|
      t = o.terms
      t["scope"] == "all" || path.include?(t["category_id"]) || Array(t["items"]).include?(code) ||
        t.fetch("groups", {}).values.any? { |g| g["items"].include?(code) }
    end
  end

  def related_purchases
    PassPurchase.where("EXISTS (SELECT 1 FROM jsonb_each(snapshot->'groups') AS g WHERE g.value->'items' @> ?::jsonb)", [ code ].to_json)
  end

  def outstanding_cards
    PassCard.where(pass_purchase: related_purchases).includes(:pass_entries, :pass_purchase).find_each.count do |card|
      !card.status.in?(%w[refunded exhausted expired]) && card.groups.any? do |key, g|
        g["items"].include?(code) && (card.remaining[key].positive? || card.pass_entries.any? { |e| e.bucket == key && e.state == "held" })
      end
    end
  end

  private

  def check_rules
    errors.add(:base, "不能更换服务编号") if persisted? && will_save_change_to_code?
    errors.add(:base, "请选用启用中的服务分类") unless category&.kind == "service" && category.active?
    errors.add(:base, "选择无需额外技能时，请先移除条件") if rules["no_skill_required"] && requirements.present?
    errors.add(:base, "请核对所需资料") unless Patients::OrderAccess.types?(rules.fetch("required_documents", []))
    return unless enabled?

    errors.add(:base, "开始销售前请填写预计时长") unless duration
    errors.add(:base, "请明确本人是否参与") unless [ true, false ].include?(rules["requires_presence"])
    groups = requirements
    unless rules["no_skill_required"] == true || groups.present?
      errors.add(:base, "请填写技能条件组，或明确选择无需额外技能")
    end
    errors.add(:base, "提前时间无效") unless rules.fetch("advance_booking", 0).is_a?(Integer) && rules.fetch("advance_booking", 0) >= 0
  end
end
