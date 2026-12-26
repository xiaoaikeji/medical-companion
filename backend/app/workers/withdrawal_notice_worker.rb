class WithdrawalNoticeWorker
  include Sidekiq::Job

  def perform(log_id)
    :pending if Withdrawals::Notice.pending(log_id)
  end
end
