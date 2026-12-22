class Coupon < ApplicationRecord
  belongs_to :user
  belongs_to :app, optional: true
  belongs_to :marketing_offer
  belongs_to :replacement_for, class_name: "Coupon", optional: true
  has_many :marketing_events
  attr_readonly :user_id, :app_id, :marketing_offer_id, :source, :snapshot, :starts_at, :expires_at

  def self.with_status(value, now = Time.current)
    ready = where(state: "available")
    case value
    when "available" then ready.where(starts_at: ..now).where("expires_at > ?", now)
    when "future" then ready.where("starts_at > ?", now)
    when "expired" then ready.where(expires_at: ..now).or(where(state: "expired"))
    else where(state: value)
    end
  end

  def status(now = Time.current)
    return state unless state == "available"
    return "expired" if expires_at <= now

    starts_at > now ? "future" : "available"
  end
end
