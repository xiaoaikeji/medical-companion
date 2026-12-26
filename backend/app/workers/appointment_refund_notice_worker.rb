# A cancellation may independently notify the assignee. Only the buyer's
# refund takes this path, and only once the original audit has committed.
class AppointmentRefundNoticeWorker
  include Sidekiq::Job

  def self.enqueue_after_commit(log)
    return unless Appointments::BuyerRefundEvidence::ACTIONS.key?(log.action) && log.details["refund_no"].present?

    order_id, log_id = log.target_id, log.id
    ActiveRecord.after_all_transactions_commit do
      perform_async(log_id) if Appointments::BuyerRefundEvidence.resolve(order_id: order_id, log_id: log_id)
    rescue StandardError => error
      Rails.logger.warn("退款提醒待复查 log_id=#{log_id} #{error.class}")
    end
  end

  def perform(log_id)
    return if Order.current_transaction.open?

    Order.uncached do
      event = Log.find_by(id: log_id, category: "appointment", target_type: "Order", status: "success")
      next unless event && Appointments::BuyerRefundEvidence::ACTIONS.key?(event.action)
      Order.transaction do
        order = Order.appointments.lock.find_by(id: event.target_id)
        next unless order
        Appointments::BuyerNotice.new(order, event, lock_segment: true).queue
      end
    end
  rescue Appointments::BuyerNotice::Skip
    # The application may have been reviewed or the receipt disputed in transit.
    nil
  end
end
