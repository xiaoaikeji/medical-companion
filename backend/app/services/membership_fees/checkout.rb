module MembershipFees
  class Checkout
    def initialize(session, http:)
      PurchasePaymentChannel.verify_transport!(http)
      raise Patients::Denied if Rails.env.production? && !session.is_a?(MiniProgramRole::BuyerSession)
      @session, @http = session, http
      @channel = Payments.new(receiver: self, http: http)
    end

    def checkout!(id, client_ip: nil)
      number, identity = owned(id: Directory.id(id)) do |order, buyer, account|
        raise Payments::Error, "请核实会费购买状态" unless order.expires_at&.future? && !order.payment["closing"]
        account.check_credit!
        account.ensure_available!
        account.prepare!(number: order.number)
        order.reload
        unless order.payment_no
          no = Payment.reserve_payment_number!
          p = @channel.prepare(app: buyer.app, identity: buyer, payment_no: no, amount_cents: order.cents)
          order.update!(payment_no: no, payment: p.slice("appid", "version", "config_ref", "prepay_attempted").merge(
            "channel" => "wechat", "mch_id" => p.fetch("merchant_id"), "payer_id" => buyer.openid,
            "identity_id" => buyer.id, "app_id" => buyer.app.id))
        end
        [ order.payment_no, buyer ]
      end
      result = @channel.checkout(number, app: identity.app, identity: identity, description: "会员付费升级", client_ip: client_ip)
      owned(payment_no: number) do |order, _, account|
        raise Payments::Unavailable unless order.expires_at.future? && !order.payment["closing"] && !order.payment["issue"]
        account.prepare!(number: order.number)
        { payment_no: number, expires_at: order.expires_at, payment_params: result.fetch("payment_params") }
      end
    end

    def with_payment(number)
      owned(payment_no: number) { |row, _, account| yield Payment.new(row, account, checkout: true) }
    end

    # Original transaction only. An abandoned cashier is not proof of closure.
    def check!(id, close: false)
      number = owned(id: Directory.id(id)) do |row, _, account|
        next unless row.state.in?(%w[created paying])
        if close || row.expires_at <= Time.current
          unless row.payment["prepay_attempted"]
            raise Payments::InvalidResult unless PurchasePaymentSweep.unsubmitted?(row)
            account.settle!(number: row.number, cents: 0, outcome: "closed")
            next
          end
          row.update!(payment: row.payment.merge("closing" => true))
        end
        row.payment_no if row.payment["prepay_attempted"]
      end
      return unless number
      Payments::OrderLock.try_synchronize(:checkout, number) do
        channel = Payments.new(receiver: Payment, http: @http)
        closing = owned(payment_no: number) { |row| row.payment["closing"] }
        closing ? channel.close(number) : channel.query(number)
      end || raise(Payments::CheckoutInFlight)
    end

    private

    def owned(**filter)
      Account.owner(@session) do |account, identity|
        order = account.records.fees.lock.find_by(**filter, app: identity.app)
        raise Patients::Denied unless order && order.fee["identity_id"] == identity.id &&
          (!order.payment_no || order.payment.values_at("identity_id", "payer_id") == [ identity.id, identity.openid ])
        yield order, identity, account
      end
    end
  end
end
