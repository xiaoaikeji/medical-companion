namespace :appointments do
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
