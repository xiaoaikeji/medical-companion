class PassGiftExpiryWorker
  include Sidekiq::Job

  def self.enqueue(event_id, deadline)
    ActiveRecord.after_all_transactions_commit do
      perform_at(deadline.ceil, event_id)
    rescue StandardError => error
      Rails.logger.warn("赠卡超时待核实 event_id=#{event_id} #{error.class}")
    end
  end

  def perform(event_id)
    PassGiftExpiry.call(event_id)
  end
end
