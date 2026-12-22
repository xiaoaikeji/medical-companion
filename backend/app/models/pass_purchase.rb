class PassPurchase < ApplicationRecord
  belongs_to :user
  belongs_to :app, optional: true
  belongs_to :marketing_offer
  has_one :pass_card
  has_many :marketing_events
  attr_readonly :number, :user_id, :app_id, :marketing_offer_id, :snapshot
end
