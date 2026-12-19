class PointOperation < ApplicationRecord
  belongs_to :user
  belongs_to :actor, class_name: "Admin", optional: true
  belongs_to :reference, class_name: "PointOperation", optional: true
  has_many :entries, -> { order(:id) }, class_name: "PointEntry"

  def readonly? = persisted?
end
