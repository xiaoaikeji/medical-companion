class AppointmentCompletionWorker
  include Sidekiq::Job

  sidekiq_options retry: false

  def perform
    failures = Appointments::Completion.run
    raise Catalog::Error, "有 #{failures.size} 笔完单待复查" if failures.any?
  end
end
