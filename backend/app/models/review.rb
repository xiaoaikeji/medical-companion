class Review < ApplicationRecord
  STATES = { 0 => "待检测", 1 => "已通过", 2 => "检测异常", 3 => "已隐藏" }.freeze
  DIRECTIONS = { 1 => "下单人评价服务人员", 2 => "服务人员评价下单人" }.freeze

  belongs_to :order
  belongs_to :taker
  belongs_to :worker, class_name: "User"
  has_many_attached :photos
  has_many_attached :appeal_photos
  attr_readonly :order_id, :direction, :taker_id, :worker_id
  self.filter_attributes += [ :content ]

  validates :direction, inclusion: { in: DIRECTIONS.keys }
  validates :rating, inclusion: { in: 1..5 }
  validates :status, inclusion: { in: STATES.keys }
  validate :check_origin
  before_destroy { throw :abort }

  scope :published, -> { where(direction: 1, status: 1) }

  CONTROL = "orders.details->'review_controls'->(reviews.direction::text)".freeze
  scope :following, -> { joins(:order).where("#{CONTROL}#>>'{follow_up,status}' IN ('pending','processing')") }
  scope :appealing, -> {
    joins(:order).where("EXISTS (SELECT FROM jsonb_each(#{CONTROL}->'appeals') a WHERE a.value->>'status' IN ('pending','processing'))")
  }

  def self.scores(ids)
    published.where(taker_id: ids).group(:taker_id).pluck(:taker_id, Arel.sql("AVG(rating)"), Arel.sql("COUNT(*)"))
      .to_h { |id, score, count| [ id, "#{score.round(2).to_s('F').delete_suffix('.0')} 星 · #{count} 条" ] }
  end

  def self.cases_preserved?(previous, current)
    return false unless previous.fetch("thresholds", {}).all? { |key, value| current.dig("thresholds", key) == value }
    if (task = previous["follow_up"])
      newer = current["follow_up"]
      return false unless newer && newer["submitted_at"] == task["submitted_at"] &&
        (task["status"] != "processing" || newer["status"].in?(%w[processing closed])) &&
        newer.fetch("events", []).take(task["events"].size) == task["events"] &&
        newer.fetch("notified", []).take(task["notified"].size) == task["notified"] &&
        (task["status"] != "closed" || newer.slice("status", "closed_at", "operator_id") == task.slice("status", "closed_at", "operator_id"))
    end
    previous.fetch("appeals", {}).all? do |no, item|
      newer = current.dig("appeals", no)
      next true if item == newer
      next false unless newer && item.except("status").all? { |key, value| newer[key] == value }
      { "pending" => "processing", "processing" => "closed" }.fetch(item["status"], nil) == newer["status"] && newer["status"].present?
    end
  end

  def self.preserved?(previous, current)
    return true if previous == current
    return false unless current.is_a?(Hash) && cases_preserved?(previous, current)
    return false unless current["history"].is_a?(Array) && current["edits"].is_a?(Integer) &&
      current["version"].is_a?(Integer)
    return false unless previous.slice("first_public_at", "edit_until").all? { |key, value| current[key] == value } &&
      current["edits"].in?(previous["edits"]..1) && current["version"].in?(previous["version"]..previous["version"] + 1) &&
      current.fetch("moderation", []).take(previous.fetch("moderation", []).size) == previous.fetch("moderation", []) &&
      current.fetch("history", []).size == current["version"]
    previous.fetch("history").each_with_index.all? do |old, index|
      item = current["history"][index]
      next true if old == item
      next false unless index == current["history"].length - 1 && item &&
        old.except("checks", "receipts", "result", "published_at") == item.except("checks", "receipts", "result", "published_at")
      (!old["published_at"] || old["published_at"] == item["published_at"]) &&
        old["checks"].keys.sort == item["checks"].keys.sort &&
        old["checks"].all? { |k, value| value == "pending" || item["checks"][k] == value } &&
        old.fetch("receipts", {}).all? { |k, value| item.dig("receipts", k) == value }
    end
  end

  def control = order.details.dig("review_controls", direction.to_s)
  def follow_up = control["follow_up"]
  def appeal = control["appeals"]&.values&.sole
  def appealed_version = control["history"].find { |entry| entry["version"] == appeal.fetch("version") }
  def current = control.fetch("history").last
  def public? = direction == 1 && status == 1
  def label = public? ? "已公开" : STATES.fetch(status)

  def public_name
    name = order.user.nickname.to_s.strip
    return "匿名用户" unless name.match?(/\A[\p{Han}]{3,}\z/) && !name.match?(/电话|联系|微信|加微|手机|一|二|三|四|五|六|七|八|九|零/)
    "#{name.first}＊＊"
  end

  def seal(value, purpose)
    Appointments::ReviewPhoto.cipher.encrypt_and_sign(value, purpose: [ order_id, direction, version, purpose ].join("/"))
  end

  def read(value, purpose, number = version)
    return if value.nil?
    Appointments::ReviewPhoto.cipher.decrypt_and_verify(value, purpose: [ order_id, direction, number, purpose ].join("/")) ||
      raise(Patients::Denied)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    raise Patients::Denied
  end

  private

  def check_origin
    unless order&.status == "completed" && order.completed_at && !order.supplement? && worker_id != order.user_id &&
        control && control["version"] == version && current.values_at("version", "rating", "content") == [ version, rating, content ] &&
        status == (control["hidden"] ? 3 : current["result"])
      errors.add(:base, "请核对原单和评价版本")
    end
  end
end
