class Taker < ApplicationRecord
  STATUSES = { 0 => "待审核", 1 => "接单中", 2 => "已驳回", 3 => "已停用", 4 => "休息中" }.freeze
  GENDERS = { 1 => "男", 2 => "女" }.freeze

  self.filter_attributes += %i[name phone nickname profile audit note]
  belongs_to :user, optional: true
  belongs_to :area
  has_many :taker_skills, dependent: :restrict_with_error
  scope :live, -> { where(deleted_at: nil) }
  normalizes :name, :phone, :nickname, :note, with: ->(value) { value.strip.presence }
  validates :name, :nickname, presence: { message: "请填写此项" }, length: { maximum: 100, message: "最多填写 100 个字" }
  validates :phone, format: { with: /\A\+?\d[\d ()-]*\d\z/, message: "请填写联系电话" },
    length: { maximum: 30, message: "联系电话最多 30 个字符" }
  validates :status, inclusion: { in: STATUSES.keys }
  validate :check_range
  before_update :revoke_staff_sessions
  before_destroy { throw :abort }

  def self.manage?(admin, access)
    admin.enabled? && admin.role.in?(%w[operator super_admin]) && access.global?
  end

  # Coverage describes geography only. Neither the booking entrance nor staffing
  # eligibility is implied. A city-only location has no districts in its path.
  def self.covering(location)
    path = location.lineage.map { |node| node.id.to_s }
    live.where(area_id: path).where(<<~SQL.squish, path)
      COALESCE(profile->'area_ids', '[]') = '[]' OR EXISTS (
        SELECT FROM jsonb_array_elements(profile->'area_ids') AS selected
        WHERE selected::text IN (?)
      )
    SQL
  end

  def area_ids = profile.fetch("area_ids", [])
  def approved?(id) = Array(audit["approved_service_ids"]).include?(id)
  def blocked?(id) = Array(audit["blocked_service_ids"]).include?(id)
  def excluded?(id) = Array(profile.dig("preferences", "excluded_service_ids")).include?(id)
  def schedule = profile.fetch("schedule", {})
  def status_label = STATUSES.fetch(status)
  # Recovery uses a recorded transition, never the text of a historical note.
  def suspended_from
    return unless status == 3

    event = Log.where(source: "admin", category: "personnel", status: "success", actor_type: "Admin",
      target_type: "Taker", target_id: id, action: TakerChange::DECISIONS.keys).order(id: :desc)
      .pick(:action, Arel.sql("details->'before_status'"), Arel.sql("details->'after_status'"))
    event[1] if event && event[0] == "taker.suspend" && event[1].in?([ 1, 4 ]) && event[2] == 3
  end

  def review_result
    return "审核通过" if status.in?([ 1, 4 ]) || suspended_from

    status == 3 ? "暂无可用审核结果" : status_label
  end

  def range_label(areas, full: false)
    return "主地区及全部下级" if area_ids.empty?

    area_ids.map do |id|
      next "地区待核实" unless (node = areas[id])

      full ? node.full_path : node.fullname
    end.join("、")
  end

  private

  # Going on rest does not end the worker's authority over existing jobs.
  def revoke_staff_sessions
    if will_save_change_to_user_id? || will_save_change_to_deleted_at? || (will_save_change_to_status? && !status.in?([ 1, 4 ]))
      self.staff_epoch += 1
    end
  end

  def check_range
    unless area
      errors.add(:area_id, "请选择主地区")
      return
    end
    ids = area_ids
    return if ids.is_a?(Array) && ids.empty?
    if !ids.is_a?(Array) || !ids.all? { |id| id.is_a?(Integer) && Directory.id(id) } ||
        (ids - (Area.subtree_ids(area) - [ area_id ])).any?
      errors.add(:area_ids, "服务范围只能选择当前主地区的下级地区，请清空或重新选择")
    end
  end
end
