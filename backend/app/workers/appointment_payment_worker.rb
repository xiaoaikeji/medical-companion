class AppointmentPaymentWorker
  include Sidekiq::Job

  # The next periodic scan retries unresolved orders independently.
  sidekiq_options retry: false

  def perform
    failures = Appointments::PaymentSweep.run
    failures.concat(Appointments::RefundReview.sweep)
    raise Payments::Unavailable, "有 #{failures.size} 笔预约收款或取消退款待复查" if failures.any?
  end
end
