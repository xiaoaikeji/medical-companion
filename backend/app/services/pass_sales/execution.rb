module PassSales
  class Execution < Appointments::RefundExecution
    def initialize(id, refund_no:, http:)
      raise Payments::Unavailable unless Rails.env.test? || (Rails.env.development? && http != HttpConnection)
      super
    end

    def receipt_class = Receipt
    private def orders = PassPurchase.where(id: @id)
    private def locked(scope, &block) = Payment.locked(scope, &block)
    private def synchronize(number, &block) = Payments::OrderLock.try_synchronize(:refund, number, &block)

    def with_payment(number)
      Payment.locked(orders.where(payment_no: number)) { |row| yield Payment.new(row, execution: @number) }
    end
  end
end
