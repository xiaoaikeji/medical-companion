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

    def with_payment(number)
      Order.uncached do
        payment = orders.where(payment_no: number)
        hint = payment.select(:refund).take
        item = hint&.overtime_refunds&.find { |r| r["refund_no"] == @number }
        raise Payments::InvalidResult unless item
        if item["attempted"]
          # A query or late receipt must still work after an account is disabled.
          next PaymentReceiver.locked(payment) do |row|
            raise Payments::InvalidResult unless receipt_class.new(row, @number).item["attempted"]
            yield receiver(row)
          end
        end

        reviewer = Admin.find_by(id: item["reviewer_id"])
        Admins::UserAccess.with_order_handler(reviewer) do |scope, actor|
          OvertimeRefundBindings.new(@parent_id, @id, @number).review(scope) do |_parent, row|
            current = receipt_class.new(row, @number).item
            raise Payments::InvalidResult unless row.payment_no == number && current["reviewer_id"] == actor.id
            yield receiver(row)
          end
        end
      end
    end

    def receipt_class = OvertimeRefundReceipt
    private def receiver(row) = PaymentReceiver.new(row, execution: @number, receipt_class: receipt_class)
    private def orders = Order.for_parents(@parent_id).where(id: @id)
    private def parent_key = @parent_id
  end
end
