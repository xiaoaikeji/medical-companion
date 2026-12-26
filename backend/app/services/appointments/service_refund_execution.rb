module Appointments
  # Explicit opt-in for the base service. Reuse the original payment mutex,
  # signed protocol and query-only recovery after any committed attempt.
  class ServiceRefundExecution < RefundExecution
    def receipt_class = ServiceRefundReceipt

    def with_payment(number)
      ServiceRefund.with_review_locks(orders.where(payment_no: number), @number, execution: true) do |order|
        yield PaymentReceiver.new(order, execution: @number, receipt_class: receipt_class)
      end
    end

    def self.follow_up!(...) = ServiceRefund.follow_up!(...)
  end
end
