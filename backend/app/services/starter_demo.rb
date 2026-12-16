module StarterDemo
  class SubmissionBlocked < StandardError; end

  MESSAGE = "当前为演示系统，无法提交。"

  def self.enabled?
    value = ENV.fetch("STARTER_DEMO_MODE") { Rails.application.credentials[:starter_demo_mode] }
    %w[1 true on yes].include?(value.to_s.downcase.strip)
  end
end
