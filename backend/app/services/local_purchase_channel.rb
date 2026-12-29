# MembershipFees::Checkout and PassSales::Checkout accept only a controlled
# transport. Capture the explicitly installed Faraday test stubs, never the
# mutable default network adapter. There is no request or environment switch.
class LocalPurchaseChannel
  class Unavailable < StandardError; end

  def self.for!(identity)
    raise Unavailable unless Rails.env.test? || Rails.env.development?
    adapter = Faraday.default_adapter
    raise Unavailable unless adapter.is_a?(Class) && adapter <= Faraday::Adapter::Test &&
      adapter.respond_to?(:stubs) && identity.last_sign_in_at && identity.openid.present?
    stubs = adapter.stubs
    raise Unavailable unless stubs.is_a?(Faraday::Adapter::Test::Stubs) && !stubs.empty? &&
      Rails.application.config.x.payments.receiver == Appointments::PaymentReceiver

    # Validate without reserving a payment configuration, number or balance.
    WechatPaySettings.new.material!(check_optional: false)
    new(stubs)
  rescue IntegrationSettings::ConfigurationError
    raise Unavailable
  end

  def initialize(stubs)
    @stubs = stubs
  end

  def build(origin, ssl: {})
    Faraday.new(url: origin, ssl: ssl.merge(verify: true)) do |connection|
      connection.adapter Faraday::Adapter::Test, @stubs
    end
  end
end
