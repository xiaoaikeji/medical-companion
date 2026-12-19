class PointEntry < ApplicationRecord
  self.table_name = "points"

  belongs_to :user
  belongs_to :point_operation
  belongs_to :source, class_name: "PointEntry", optional: true

  def readonly? = persisted?
end
