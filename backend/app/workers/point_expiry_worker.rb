class PointExpiryWorker
  include Sidekiq::Job

  def perform
    return unless Points.enabled?

    due = PointEntry.where(expires_at: ..Time.current).select(:user_id)
    User.where(id: due).find_each do |user|
      Points::Ledger.new(user).expire!
    rescue Points::Mismatch => error
      Log.record!(category: "points", action: "points.reconcile", source: "job", target: user,
        status: "failed", details: { reason: error.message })
      Rails.error.report(error, handled: true, context: { user_id: user.id })
    end
  end
end
