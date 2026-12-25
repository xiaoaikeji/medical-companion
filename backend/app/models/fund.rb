class Fund < ApplicationRecord
  COMMISSION = 1
  belongs_to :user
  belongs_to :order

  def readonly? = persisted? || super
end
