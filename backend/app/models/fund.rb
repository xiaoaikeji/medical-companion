class Fund < ApplicationRecord
  COMMISSION = 1
  FREEZE = 2
  RELEASE = 3
  TRANSFER = 4
  RECOVERY = 5
  COMPENSATION = 6
  CORRECTION = 7
  belongs_to :original_fund, class_name: "Fund", optional: true
  belongs_to :user
  belongs_to :order, optional: true
  belongs_to :withdrawal, optional: true

  def readonly? = persisted? || super
end
