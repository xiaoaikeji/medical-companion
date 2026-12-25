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

  def refund_pending?
    pass_purchase.pending_refunds.any? || pass_entries.exists?(kind: "refund", state: "held")
  end

  # Older standalone holds have no scope evidence. Keep their original freeze.
  def refund_frozen?
    pending = pass_purchase.pending_refunds
    return true if pending.any? { |row| row["card_action"] == "void" }
    known = pending.flat_map { |row| row.fetch("entry_ids", []) }
    pass_entries.where(kind: "refund", state: "held").where.not(id: known).exists?
  end

  def status(now = Time.current)
    return "refunded" if pass_purchase.state.in?(%w[refunded retired])
    return "held" if pass_purchase.pending_refunds.any? { |row| row["card_action"] == "void" }
    return "expired" if (expires_at || activate_by) && (expires_at || activate_by) <= now
    return "gifting" if gifting?(now)
    return "held" if remaining.values.sum.zero? && pass_entries.any? { |row| row.state == "held" }
    return "exhausted" if remaining.values.sum.zero?

    activated_at ? "active" : "inactive"
  end
end
