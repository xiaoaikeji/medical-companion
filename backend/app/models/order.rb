class Order < ApplicationRecord
  STATES = { "coordinating" => "待客服协调", "pending_payment" => "待支付", "pending_settlement" => "待权益结清", "pending_confirmation" => "待确认",
    "scheduled" => "待服务", "in_service" => "服务中", "pending_completion" => "待用户确认完成",
    "completed" => "已完成", "cancelled" => "已取消" }.freeze
  PAYMENTS = { "unpaid" => "未支付", "paying" => "支付中", "paid" => "已支付",
    "covered" => "权益结清", "closed" => "未付关闭" }.freeze
  REFUNDS = { "none" => "无退款", "processing" => "退款中", "partial" => "部分退款", "full" => "全部退款" }.freeze

  belongs_to :user
  belongs_to :app
  belongs_to :patient
  belongs_to :service
  belongs_to :area
  belongs_to :hospital, optional: true
  belongs_to :taker, optional: true
  attr_readonly :app_id, :user_id, :order_no, :service_id, :snapshot, :idempotency_key, :request_digest
  self.filter_attributes += %i[checkout snapshot details idempotency_key request_digest]
  scope :unfinished, -> { where.not(status: %w[completed cancelled]) }

  validates :order_no, format: { with: BusinessNumber::FORMAT }, on: :create
  validates :idempotency_key, format: { with: /\A[a-zA-Z0-9_-]{1,64}\z/ }
  validates :status, inclusion: { in: STATES.keys }
  validates :payment_status, inclusion: { in: PAYMENTS.keys }
  validates :refund_status, inclusion: { in: REFUNDS.keys }
  validate :check_origin
  validate :preserve_checkout, on: :update
  validate :check_people
  before_destroy { throw :abort }

  def self.origin_for(app)
    { "platform" => app.provider, "appid" => app.appid, "name" => app.nickname.presence || "微信小程序 ##{app.id}" }
  end

  def serializable_hash(*) = { "id" => id, "order_no" => order_no }
  def item = snapshot.fetch("item")
  def source = details.fetch("source")
  def location = snapshot.fetch("location")
  def coordination = details.dig("assignment", "coordination") || {}
  def amount_due = priced? ? payable : nil

  def payment_open?(now = Time.current)
    !!(checkout && status == "pending_payment" && payment_status == "unpaid" && payable.positive? && expires_at && now < expires_at)
  end

  private

  def preserve_checkout
    return unless checkout_in_database
    if will_save_change_to_checkout? || will_save_change_to_expires_at? || will_save_change_to_payable? || will_save_change_to_priced?
      errors.add(:base, "请保留已确认的价格、权益及付款截止时间")
    end
  end

  def check_origin
    if new_record?
      unless app&.code_capable? && app.accessible? && details["source"] == Order.origin_for(app) &&
          UserApp.for_app(app).exists?(user_id: user_id, status: "active")
        errors.add(:base, "请核对订单来源")
      end
    elsif will_save_change_to_details?
      fields = %w[source contact emergency_contact address hospital_name]
      errors.add(:base, "请保留下单时确认的资料") if details.slice(*fields) != details_in_database.slice(*fields)
    end
  end

  def check_people
    errors.add(:base, "请核对服务对象") unless patient && patient.user_id == user_id && !(new_record? && patient.deleted_at)
    if taker_id && (!taker&.user_id || taker.user_id == user_id)
      errors.add(:base, "下单用户不能承接本单")
    end
  end
end
