module Appointments
  # The same advisory lock as Payments.checkout spans both query and close.
  # Never hold a database row lock while calling the channel.
  module PaymentSweep
    module_function

    def run
      failures = []
      Order.where(status: "pending_payment").where.not(checkout: nil)
        .where("expires_at <= ? OR payment->>'prepay_attempted' = 'true' OR payment->>'closing' = 'true'", Time.current).find_each do |order|
        check!(order.id)
      rescue StandardError => error
        Rails.logger.warn("Appointment payment check deferred (order #{order.id}, #{error.class.name})")
        failures << order.id
      end
      failures
    end

    def check!(id)
      number = PaymentReceiver.locked(Order.where(id: id)) do |order|
        next unless order.status == "pending_payment" && order.checkout && order.expires_at
        next if PaymentReceiver::MANUAL.include?(order.payment["issue"])
        if !order.payment_no && (order.expires_at <= Time.current || order.payment["closing"])
          Settlement.for(order).close!({}) if order.payment_status == "unpaid" && order.payment.except("closing").empty?
          next
        end
        order.payment_no
      end
      return unless number

      Payments::OrderLock.try_synchronize(:checkout, number) do
        # Set only when this check, holding the checkout lock, proves that no
        # money is in flight. A skipped or inconclusive check never sets it.
        not_paid = false
        action = PaymentReceiver.locked(Order.where(id: id, payment_no: number)) do |order|
          next unless order.status == "pending_payment"
          payment = order.payment
          next if PaymentReceiver::MANUAL.include?(payment["issue"])
          absent = payment["prepay_attempted"] == false || payment["prepay_outcome"] == "rejected"
          if order.expires_at > Time.current && !payment["closing"]
            next :query unless absent
            not_paid = true
          elsif absent
            Settlement.for(order).close!(payment) if order.payment_status == "unpaid" && !payment["issue"]
            next
          else
            order.update!(payment: payment.merge("closing" => true))
            next :close
          end
          nil
        end
        if action == :query
          result = Payments.new.query(number)
          not_paid = result && result[:kind] == :payment && result[:payment_no] == number && result[:state] == "NOTPAY"
        end
        Payments.new.close(number) if action == :close
        not_paid ? :not_paid : true
      end
    rescue Payments::Unavailable, Payments::ChannelError, WechatPaySettings::Invalid
      PaymentReceiver.flag(number, "unknown") if number
      raise
    end
  end
end
