class Fund < ApplicationRecord
  COMMISSION = 1
  COMPENSATION = 6
  belongs_to :user
  belongs_to :order

  def readonly? = persisted? || super
end
