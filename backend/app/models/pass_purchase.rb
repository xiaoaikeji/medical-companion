class PassPurchase < ApplicationRecord
  belongs_to :user
  belongs_to :app, optional: true
  belongs_to :marketing_offer
  has_one :pass_card
  has_many :marketing_events
  self.filter_attributes += [ :payment, :refund ]
  def refund_items = refund.fetch("items", [])
  def pending_refunds = refund_items.select { |item| item["status"].in?(Appointments::RefundBalance::OPEN) }
  def order_no = number
  def checkout = snapshot
  def payable = snapshot.fetch("due")

  attr_readonly :number, :user_id, :app_id, :marketing_offer_id, :snapshot
end
