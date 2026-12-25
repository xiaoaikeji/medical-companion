class Fund < ApplicationRecord
  COMMISSION = 1
  RECOVERY = 5
  COMPENSATION = 6
  CORRECTION = 7
  belongs_to :original_fund, class_name: "Fund", optional: true
  belongs_to :user
  belongs_to :order

  def readonly? = persisted? || super
end
