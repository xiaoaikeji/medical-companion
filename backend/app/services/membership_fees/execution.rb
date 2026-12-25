module MembershipFees
  class Execution < Appointments::RefundExecution
    def initialize(id, refund_no:, http:)
      raise Payments::Unavailable unless Rails.env.test? || (Rails.env.development? && http != HttpConnection)
      super
    end

    def receipt_class = Receipt
    private def orders = MembershipRecord.fees.where(id: @id)
    private def locked(scope, &block) = Account.locked(scope, &block)
    private def synchronize(number, &block) = Payments::OrderLock.try_synchronize(:refund, number, &block)

    def with_payment(number)
      locked(orders.where(payment_no: number)) { |row, account| yield Payment.new(row, account, execution: @number) }
    end
  end
end
