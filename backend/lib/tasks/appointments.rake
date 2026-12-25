namespace :appointments do
  desc "Recheck one completed appointment or overtime commission by ORDER_ID"
  task commission: :environment do
    id = ENV.fetch("ORDER_ID")
    abort "Please specify one ORDER_ID" unless id.match?(/\A[1-9]\d{0,17}\z/)
    puts AppointmentCommissionWorker.new.perform(id)
  end

  desc "Recheck appointment completion deadlines and pending benefits"
  task complete: :environment do
    AppointmentCompletionWorker.new.perform
  end

  desc "Recheck pending appointment payments and close expired unpaid orders"
  task reconcile: :environment do
    failed = Appointments::PaymentSweep.run
    abort "Pending checks: #{failed.size}" if failed.any?
  end
end
