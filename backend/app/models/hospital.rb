class Hospital < ApplicationRecord
  include BusinessReferences
  protect_business_reference("该院区还有未完成预约，请先处理相关订单") do |hospital|
    Order.unfinished.exists?(hospital_id: hospital.id)
  end
  attr_accessor :position_action, :location_confirmed

  belongs_to :area, optional: true
  scope :current, -> { where(deleted_at: nil) }
  scope :selectable, -> { current.where(enabled: true) }
  scope :by_position, -> { order(:sort, :id) }
  normalizes :name, :address, :note, with: ->(value) { value.strip.presence }
  validates :name, :address, presence: { message: "不能为空" }
  validates :name, length: { maximum: 200 }
  validates :address, length: { maximum: 500 }
  validates :area, presence: { message: "请选择实际所在地区" }
  validates :sort, numericality: { only_integer: true, in: 0..2_147_483_647, message: "请填写非负整数" }
  validates :longitude, numericality: { in: -180..180, message: "经度须在 -180 到 180 之间" }, allow_blank: true
  validates :latitude, numericality: { in: -90..90, message: "纬度须在 -90 到 90 之间" }, allow_blank: true
  validate :complete_point
  validate :unique_campus
  before_destroy { throw :abort }

  def self.matching(query)
    query.present? ? where("name ILIKE ?", "%#{sanitize_sql_like(query)}%") : all
  end

  def archived? = deleted_at.present?

  def unavailable_reason(open_directory)
    return "已归档" if archived?
    return "院区停用" unless enabled?
    return "列表已关闭" unless open_directory
    "地区未开放" unless area.covered_by
  end

  private

  def complete_point
    if longitude.nil? != latitude.nil?
      errors.add(:longitude, "经度和纬度要一起填写或清除")
    elsif longitude&.zero? && latitude&.zero?
      errors.add(:longitude, "请选择有效位置")
    end
  end

  def unique_campus
    return if archived? || !area || name.blank? || address.blank?

    if self.class.current.where(area_id: area_id, name: name, address: address).where.not(id: id).exists?
      errors.add(:name, "该地区已有同名同址院区，请核实后再操作")
    end
  end
end
