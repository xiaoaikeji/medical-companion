module Appointments
  # Owner-only entry points. Browser input never supplies amounts, provider
  # identity, payment numbers, or a successful outcome.
  class Payment
    # Read after query!: true only when that query proved the buyer may pay again.
    attr_reader :retry_eligible

    def initialize(session)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      @session = session
    end

    def cover!(id, ticket:)
      owned(id) do |order|
        raise Patients::Denied if order.supplement?
        Settlement.new(order).cover!(ticket)
      end
    end

    def checkout!(id, client_ip: nil)
      number, identity, description = prepare!(id)
      result = Payments.new(receiver: self).checkout(number, app: identity.app, identity: identity,
        description: description, client_ip: client_ip)
      owned(id) do |order, current|
        verify_identity!(order, current)
        verify_checkout!(order)
        { payment_no: number, payment_params: result.fetch("payment_params"), expires_at: order.expires_at }
      end
    rescue Payments::CheckoutInFlight, Payments::PrepayRejected
      raise
    rescue Payments::Unavailable, Payments::InvalidResult, Payments::ChannelError
      PaymentReceiver.flag(number, "unknown") if number
      raise
    end

    def query!(id)
      @retry_eligible = false
      number = owned(id) do |order, identity|
        verify_identity!(order, identity) if order.payment_no
        order.payment_no
      end
      checked = PaymentSweep.check!(id) if number
      owned(id) do |order, identity|
        verify_identity!(order, identity) if order.payment_no
        @retry_eligible = checked == :not_paid && order.payment_no == number && order.payment_open?
        { status: order.status, payment_status: order.payment_status, paid_at: order.paid_at,
          payable: order.amount_due, paid: order.reported_paid, expires_at: order.expires_at,
          review: order.payment_review? }
      end
    end

    # Payments calls this both before a network attempt and after its return.
    def with_payment(number)
      PaymentReceiver.with_payment(number, session: @session) do |receiver, order, identity|
        verify_identity!(order, identity)
        yield receiver
      end
    end

    private

    def owned(id)
      @session.transaction do |user, identity|
        PaymentReceiver.locked(Order.where(user: user, id: id)) { |order| yield order, identity }
      end
    rescue Payments::DeliveryError
      raise Patients::Denied
    end

    def prepare!(id)
      attempts = 0
      begin
        owned(id) do |order, identity|
          verify_identity!(order, identity) if order.payment_no
          verify_checkout!(order)
          unless order.payment_no
            number = PaymentReceiver.reserve_payment_number!
            context = Payments.new.prepare(app: identity.app, identity: identity,
              payment_no: number, amount_cents: order.payable)
            payment = context.slice("appid", "version", "config_ref", "prepay_attempted").merge(
              "channel" => "wechat", "mch_id" => context.fetch("merchant_id"), "payer_id" => context.fetch("openid"),
              "identity_id" => identity.id, "app_id" => identity.app.id)
            order.update!(payment_no: number, payment: payment)
          end
          [ order.payment_no, identity, order.supplement? ? "陪诊服务加时" : "陪诊服务预约" ]
        end
      rescue ActiveRecord::RecordNotUnique => error
        attempts += 1
        raise unless error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == "index_orders_on_payment_no" && attempts < 5
        retry
      end
    end

    def verify_checkout!(order)
      raise Payments::Error, "请核实原单付款状态和时限" unless order.payment_open?
      Settlement.for(order).check!
    end

    def verify_identity!(order, identity)
      payment = order.payment
      unless identity.last_sign_in_at && identity.user_id == order.user_id && payment["identity_id"] == identity.id &&
          identity.app.id == payment["app_id"] && identity.appid == payment["appid"] && identity.openid == payment["payer_id"]
        raise Patients::Denied, "请用发起付款的小程序和账号核实原交易"
      end
    end
  end
end
