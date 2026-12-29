class AccountHandover < ApplicationRecord
  belongs_to :user_app
  belongs_to :from_user, class_name: "User"
  belongs_to :to_user, class_name: "User"
  self.filter_attributes += %i[confirmation_digest]

  def readonly? = persisted?

  # Restriction history follows verified handovers. It must never be used
  # as a scope granting access to a former account's content.
  def self.ancestors_of(id)
    prior = []
    loop do
      parents = where(to_user_id: id).distinct.limit(2).pluck(:from_user_id)
      return prior if parents.empty?
      raise Marketing::Denied if parents.many? || prior.include?(parents.first)
      id = parents.first
      prior << id
    end
  end
end
