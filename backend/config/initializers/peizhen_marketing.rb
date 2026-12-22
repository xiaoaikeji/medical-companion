Rails.application.config.to_prepare do
  Marketing.coupons = PeizhenMarketing
  Marketing.plans = PeizhenMarketing
  Marketing.checkout = PeizhenMarketing
end
