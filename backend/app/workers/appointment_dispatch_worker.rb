class AppointmentDispatchWorker
  include Sidekiq::Job

  def perform(id = nil, attempt = nil)
    if id
      return attempt ? Appointments::Dispatch.expire!(id, attempt) : Appointments::Dispatch.direct!(id)
    end

    failures = []
    Order.where(status: "pending_confirmation").where(<<~SQL.squish).find_each do |row|
      details#>>'{assignment,direct_pending}' = 'true' OR details#>>'{assignment,status}' = 'invited'
    SQL
      if row.assignment["status"] == "invited"
        Appointments::Dispatch.expire!(row.id, row.assignment["attempt_no"]) if row.invitation_due <= Time.current
      else
        Appointments::Dispatch.direct!(row.id)
      end
    rescue StandardError => error
      Rails.logger.warn("安排复查失败 order_id=#{row.id} #{error.class}")
      failures << row.id
    end
    Appointments::Materials.follow_up!
    Appointments::Change.follow_up!
    raise Catalog::Error, "有 #{failures.size} 笔安排待复查" if failures.any?
  end
end
