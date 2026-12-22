class PassEntry < ApplicationRecord
  belongs_to :pass_card
  belongs_to :user
  attr_readonly :pass_card_id, :user_id, :number, :bucket, :kind, :item, :units, :cents
end
