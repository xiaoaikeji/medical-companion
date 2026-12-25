module Appointments
  # Single server-side handoff. A supplement is never selected through the
  # cancellation or base-service runner, even with a valid refund number.
  class OvertimeRefundExecution < RefundExecution
    def initialize(id, segment:, refund_no:, http:)
      raise Payments::Unavailable unless Rails.env.test? || (Rails.env.development? && http != HttpConnection)
      @parent_id = Directory.id(id)
      super(segment, refund_no: refund_no, http: http)
    end

    def self.follow_up!(...) = OvertimeRefund.follow_up!(...)

    def receipt_class = OvertimeRefundReceipt
    private def orders = Order.for_parents(@parent_id).where(id: @id)
    private def parent_key = @parent_id
  end
end
