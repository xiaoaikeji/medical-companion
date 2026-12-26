class AppointmentReminderWorker
  include Sidekiq::Job

  def perform(confirmation_id, minutes)
    Appointments::BookingReminder.publish(confirmation_id, minutes)
  end
end
