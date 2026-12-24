class AppointmentNoticeWorker
  include Sidekiq::Job

  def perform(log_id, reminder = false)
    Appointments::InvitationNotice.publish(log_id, reminder)
  end
end
