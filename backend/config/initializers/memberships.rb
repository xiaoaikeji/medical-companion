Rails.application.config.to_prepare do
  Memberships.policy = PeizhenMemberships
end
