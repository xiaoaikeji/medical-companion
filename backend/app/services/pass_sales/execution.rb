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
      scope = orders.where(payment_no: number)
      PassPurchase.uncached do
        PassPurchase.transaction do
          hint = scope.select(:id, :user_id, :number, :payment_no, :paid, :payment, :refund, :lock_version).take
          raise Payments::DeliveryError, "找不到原购卡单" unless hint
          item = Receipt.new(hint, @number).item
          # A committed attempt uses only its original receipt, even if
          # the reviewer or the applicant can no longer sign in.
          if item["attempted"]
            next Payment.locked(scope) do |row|
              raise Payments::InvalidResult unless Receipt.new(row, @number).item["attempted"]
              yield Payment.new(row, execution: @number)
            end
          end

          lock_reviewer!(item) if item["decision"] == "manual" && item["status"] == "approved"
          PassRefundBindings.review(scope, @number) do |row|
            unless row.lock_version == hint.lock_version && Receipt.new(row, @number).item == item
              raise Catalog::Error, "原购卡单或退款申请已变化，请重新核实"
            end
            yield Payment.new(row, execution: @number)
          end
        end
      end
    end

    private

    # Match manual review's admin and grant locks before UserApp and User.
    # Receipt#attempt! still verifies the entire approval under the order lock.
    def lock_reviewer!(item)
      Marketing.authorize!("plan", Admin.find(item.fetch("reviewer_id")), :refund)
    rescue ActiveRecord::RecordNotFound, Marketing::Error, KeyError
      raise Catalog::Error, "请重新核实审核权限和原卡依据"
    end
  end
end
