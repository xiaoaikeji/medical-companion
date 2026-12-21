class MembershipEvent < ApplicationRecord
  belongs_to :user
  belongs_to :actor, class_name: "Admin", optional: true
  def readonly? = persisted?
end
