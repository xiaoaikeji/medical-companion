class MarketingEvent < ApplicationRecord
  belongs_to :user
  belongs_to :actor, class_name: "Admin", optional: true
  belongs_to :app, optional: true
  belongs_to :coupon, optional: true
  belongs_to :pass_purchase, optional: true
  belongs_to :pass_card, optional: true
  belongs_to :pass_entry, optional: true
  def readonly? = persisted?
end
