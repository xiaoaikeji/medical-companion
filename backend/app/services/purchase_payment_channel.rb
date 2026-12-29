# Use the same configured merchant, authenticated receiver and transport as
# appointment payments. Only explicit local stubs are accepted outside production.
class PurchasePaymentChannel
  class Unavailable < Payments::Unavailable; end

  def self.for!(identity, payment: nil)
    raise Unavailable unless identity.last_sign_in_at && identity.openid.present?
    # The original merchant owns a prepared charge even after a settings change.
    if payment&.key?("config_ref")
      WechatPaySettings.fetch!(payment.fetch("config_ref"))
    else
      WechatPaySettings.new.material!(check_optional: false)
    end
    transport!
  rescue IntegrationSettings::ConfigurationError
    raise Unavailable
  end

  def self.transport!
    raise Unavailable unless receiver_ready?
    return HttpConnection if Rails.env.production?
    raise Unavailable unless Rails.env.test? || Rails.env.development?

    adapter = Faraday.default_adapter
    raise Unavailable unless adapter.is_a?(Class) && adapter <= Faraday::Adapter::Test && adapter.respond_to?(:stubs)
    stubs = adapter.stubs
    raise Unavailable unless stubs.is_a?(Faraday::Adapter::Test::Stubs) && !stubs.empty?
    new(stubs)
  end

  def self.verify_transport!(http)
    return if http && (Rails.env.test? || (Rails.env.development? && http != HttpConnection))
    raise Unavailable unless Rails.env.production? && http.equal?(HttpConnection) && receiver_ready?
  end

  def self.receiver_ready? = Rails.application.config.x.payments.receiver == Appointments::PaymentReceiver
  private_class_method :receiver_ready?, :new

  def initialize(stubs)
    @stubs = stubs
  end

  def build(origin, ssl: {})
    Faraday.new(url: origin, ssl: ssl.merge(verify: true)) do |connection|
      connection.adapter Faraday::Adapter::Test, @stubs
    end
  end
end
