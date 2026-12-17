Rails.application.config.to_prepare do
  Admins::UserAccess.policy = Admins::PeizhenUserPolicy
end
