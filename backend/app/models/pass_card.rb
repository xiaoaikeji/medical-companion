class PassCard < ApplicationRecord
  belongs_to :pass_purchase
  belongs_to :holder, class_name: "User"
  has_many :pass_entries
  has_many :marketing_events

  def groups = pass_purchase.snapshot.fetch("groups")

  def remaining
    left = groups.transform_values { |group| group.fetch("units") }
    pass_entries.each do |entry|
      left[entry.bucket] -= entry.units if entry.state.in?(%w[held confirmed])
    end
    left
  end

  def gifting?(now = Time.current) = gift_key.present? && gift_until > now

  def status(now = Time.current)
    return "refunded" if pass_purchase.state.in?(%w[refunded retired])
    return "expired" if (expires_at || activate_by) && (expires_at || activate_by) <= now
    return "gifting" if gifting?(now)
    return "held" if remaining.values.sum.zero? && pass_entries.any? { |row| row.state == "held" }
    return "exhausted" if remaining.values.sum.zero?

    activated_at ? "active" : "inactive"
  end
end
