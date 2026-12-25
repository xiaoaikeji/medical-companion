class AppointmentCommissionWorker
  include Sidekiq::Job

  # Follow the existing invitation worker's commit boundary. Rollbacks do
  # not leave a runnable job. No sweep or implicit processing of old orders.
  def self.enqueue(id, due)
    ActiveRecord.after_all_transactions_commit do
      perform_at(Time.iso8601(due).ceil, id)
    rescue StandardError => error
      Rails.logger.warn("Commission scheduling deferred (order #{id}, #{error.class.name})")
    end
  end

  def perform(order_id)
    Appointments::CommissionSettlement.call(Directory.id(order_id))
  end
end
