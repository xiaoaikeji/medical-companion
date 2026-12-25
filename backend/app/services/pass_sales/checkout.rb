module PassSales
  class Checkout
    def initialize(session, http:)
      raise Payments::Unavailable unless Rails.env.test? || (Rails.env.development? && http != HttpConnection)
      raise Patients::Denied unless session.is_a?(Patients::Session) && http
      @session = session
      @channel = Payments.new(receiver: self, http: http)
    end

    def checkout!(id, client_ip: nil)
      number, identity = owned(id: id) do |row, buyer|
        unless Marketing.plans == PeizhenMarketing && row.state == "reserved" && row.snapshot.fetch("due").positive? &&
            row.snapshot["payment_deadline"] && Time.iso8601(row.snapshot["payment_deadline"]) > Time.current &&
            row.marketing_events.exists?(action: "reserve", number: row.number, kind: "plan", user_id: row.user_id, app_id: row.app_id)
          raise Marketing::Denied
        end
        unless row.payment_no
          payment_no = "91" + Payments.generate_number.last(18)
          raise Payments::InvalidResult if Order.exists?(payment_no: payment_no)
          p = @channel.prepare(app: buyer.app, identity: buyer, payment_no: payment_no, amount_cents: row.snapshot.fetch("due"))
          row.update!(payment_no: payment_no, payment: p.slice("appid", "version", "config_ref", "prepay_attempted").merge(
            "channel" => "wechat", "mch_id" => p.fetch("merchant_id"), "payer_id" => buyer.openid,
            "identity_id" => buyer.id, "app_id" => buyer.app.id))
        end
        [ row.payment_no, buyer ]
      end
      result = @channel.checkout(number, app: identity.app, identity: identity, description: "陪诊套餐购卡", client_ip: client_ip)
      owned(id: id) { |row| { payment_no: number, payment_params: result.fetch("payment_params") } if row.state == "reserved" }
    end

    def with_payment(number)
      owned(payment_no: number) { |row| yield Payment.new(row, checkout: true) }
    end

    private

    def owned(**filter)
      @session.transaction do |user, identity|
        scope = PassPurchase.where(**filter, user: user, app: identity.app)
        raise Patients::Denied unless scope.exists?
        Payment.locked(scope) do |row|
          raise Patients::Denied if row.payment_no && row.payment.values_at("identity_id", "payer_id") != [ identity.id, identity.openid ]
          yield row, identity
        end
      end
    end
  end
end
