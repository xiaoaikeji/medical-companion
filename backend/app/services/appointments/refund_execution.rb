module Appointments
  # Explicit, single-record server handoff. There is no bulk sender or browser
  # action that initiates a transfer. Reuse the original configured channel.
  class RefundExecution
    def initialize(id, refund_no:, http: PurchasePaymentChannel.transport!)
      raise ArgumentError unless http && refund_no.is_a?(String) && Payments::NUMBER.match?(refund_no)
      PurchasePaymentChannel.verify_transport!(http)
      @id, @number = Directory.id(id), refund_no
      @payments = Payments.new(receiver: self, http: http)
    end

    def receipt_class = RefundReceipt
    private def orders = Order.appointments.where(id: @id)
    private def parent_key = @id

    # Serialize channel calls for the whole engagement, including independent
    # supplement payments. Keep the existing payment lock for other callers.
    private def synchronize(number, &block)
      Payments::OrderLock.try_synchronize(:appointment_refund, parent_key) do
        Payments::OrderLock.try_synchronize(:refund, number, &block)
      end
    end

    private def locked(scope, &block) = PaymentReceiver.locked(scope, &block)

    def run!
      raise Payments::DeliveryError, "请在核准事务提交后办理" if Order.current_transaction.open?
      number = orders.pick(:payment_no)
      raise Payments::InvalidResult unless number && Payments::NUMBER.match?(number)
      acquired = false
      synchronize(number) do
        acquired = true
        request = locked(orders.where(payment_no: number)) do |row|
          receipt_class.new(row, @number).item
        end
        if request["attempted"]
          return request if request["status"].in?(%w[succeeded failed]) && !request["issue"]
          @payments.query_refund(number, refund_no: @number)
        else
          @payments.refund(number, refund_no: @number)
        end
      end || raise(Payments::Unavailable, "本单退款正在核对")
    rescue Catalog::Error, Patients::Denied, WechatPaySettings::Invalid
      receipt_class.flag(number, @number, "blocked") if number
      raise
    rescue Payments::InvalidResult
      receipt_class.flag(number, @number, "mismatch") if number
      raise
    rescue Payments::Unavailable, Payments::ChannelError
      receipt_class.flag(number, @number, "unknown") if acquired
      raise
    end

    # Payments calls this once per short transaction. Never hold a row lock
    # across the request, and never turn a lookup into a second submission.
    def with_payment(number)
      PaymentReceiver.locked(orders.where(payment_no: number)) do |order|
        yield PaymentReceiver.new(order, execution: @number, receipt_class: receipt_class)
      end
    end

    def self.follow_up!(admin, id, version:, refund_no:, action:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        row = scope.appointments.where(id: Directory.id(id))
        raise ActiveRecord::RecordNotFound unless row.exists?
        PaymentReceiver.locked(row) do |order|
          request = order.cancellation_request
          unless request && request["refund_no"] == refund_no && order.lock_version == version &&
              order.status == "cancelled" && order.payment_status == "paid" && !order.fulfillment["started_at"] &&
              !order.completed_at && !order.taker_id && order.cancellation["taker_user_id"] != order.user_id
            raise Catalog::Error, "原单办理进度已变化，请刷新核实"
          end
          RefundReview.verify_follow_up!(order)
          case action
          when "reapply"
            CancellationRefund.new(order).reapply!(actor)
          when "benefits"
            unless request["status"] == "succeeded" && request["follow_up"].present? && !request["issue"]
              raise Catalog::Error, "请先核实原退款结果及未完成项"
            end
            RefundRestoration.new(order, request).apply!
            order.save!
            Cancellation.audit!(order, actor, "refund_benefits")
            request["follow_up"].empty?
          else
            raise Catalog::Error, "请核对退款办理方式"
          end
        end
      end
    end
  end
end
