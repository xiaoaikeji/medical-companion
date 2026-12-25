class MembershipRecord < ApplicationRecord
  belongs_to :user
  belongs_to :app, optional: true
  self.filter_attributes += [ :fee, :payment, :refund ]
  scope :fees, -> { where(kind: "purchase").where.not(app_id: nil) }
  def fee_purchase? = kind == "purchase" && app_id.present?
  def payable = cents
  def refund_items = refund.fetch("items", [])
  def pending_refunds = refund_items.select { |r| r["status"].in?(Appointments::RefundBalance::OPEN) }

  belongs_to :parent, class_name: "MembershipRecord", optional: true
  has_many :refunds, class_name: "MembershipRecord", foreign_key: :parent_id, inverse_of: :parent
  attr_readonly :user_id, :number, :kind, :parent_id

  def net = cents - refunds.where(state: "success").sum(:cents)
  def available = cents - refunds.where(state: %w[success pending approved]).sum(:cents)
  def active_purchase? = kind == "purchase" && state == "active"
end
