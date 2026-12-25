module Appointments
  # Explicit opt-in for the base service. Reuse the original payment mutex,
  # signed protocol and query-only recovery after any committed attempt.
  class ServiceRefundExecution < RefundExecution
    def receipt_class = ServiceRefundReceipt

    def self.follow_up!(...) = ServiceRefund.follow_up!(...)
  end
end
