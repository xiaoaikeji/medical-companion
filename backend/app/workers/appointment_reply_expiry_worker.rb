class AppointmentReplyExpiryWorker
  include Sidekiq::Job

  def perform
    Order.where(status: "coordinating", payment_status: "unpaid")
      .where("details#>>'{assignment,coordination,state}' = 'notified'").find_each do |row|
      due = Appointments::Coordination.deadline(row)
      next unless due && due <= Time.current

      Appointments::Coordination.expire!(row.id, version: row.lock_version)
    rescue Catalog::Error, ActiveRecord::RecordNotFound, ArgumentError => error
      Rails.error.report(error, handled: true, context: { order_id: row.id })
    end
  end
end
