module Withdrawals
  # Use only the committed terminal event. No delivery channel has been
  # verified for withdrawals; the appointment recipient cannot be reused.
  class Notice
    EVENTS = { "withdrawal.paid" => 2, "withdrawal.reject" => 3, "withdrawal.failed" => 4 }.freeze

    def self.enqueue(event)
      return unless EVENTS.key?(event.action)
      ActiveRecord.after_all_transactions_commit do
        WithdrawalNoticeWorker.perform_async(event.id)
      rescue StandardError => error
        Rails.logger.warn("提现提醒待复查 log_id=#{event.id} #{error.class}")
      end
    end

    def self.pending(id)
      event = Log.find_by(id: id, category: "withdrawal", source: "admin", status: "success",
        target_type: "Withdrawal", action: EVENTS.keys)
      return unless event
      row = Withdrawal.find_by(id: event.target_id, status: EVENTS.fetch(event.action))
      return unless row && row.withdrawal_no == event.details["number"] && row.user.status == "active"

      { event_id: event.id, user_id: row.user_id, action: event.action, text: "提现申请已处理，请查看本人提现记录" }
    end
  end
end
