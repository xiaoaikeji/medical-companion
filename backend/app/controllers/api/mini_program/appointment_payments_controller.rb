module Api
  module MiniProgram
    class AppointmentPaymentsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Receiver = ::Appointments::PaymentReceiver
      PARAMS = %w[nonceStr package paySign signType timeStamp].freeze
      SIGN_TYPES = { "v2" => "HMAC-SHA256", "v3" => "RSA" }.freeze

      # Payment opens several short transactions. Check the caller's version
      # inside its first locked session, before it can reserve a payment number.
      # Later transactions must allow Payment's own changes to the version.
      class VersionedSession < MiniProgramRole::BuyerSession
        def initialize(app:, token:, role_version:, &check)
          super
          @check = check
        end

        def transaction(**options)
          result = super(**options) do |buyer, identity|
            @check&.call(buyer, identity)
            yield buyer, identity
          end
          @check = nil
          result
        end
      end

      def checkout = payment(checkout: true)
      def query = payment(checkout: false)

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:payment.*|paySign|nonceStr|package|transaction.*|client_ip|mch_id|merchant_id|identity_id)\z/i ])
        super
      end

      def payment(checkout:)
        with_appointment_request(invalid: "invalid_appointment_payment", unavailable: "appointment_payment_unavailable") do |session, originals, body, number|
          appointment_fields!(body)
          segment = request.path_parameters[:segment_number]
          raise Patients::Denied if segment && !appointment_number?(segment)
          parent = originals.select(:id, :app_id, :patient_id, :service_id, :area_id, :hospital_id).take!
          scope = segment ? supplements(parent, segment) : originals.where(id: parent.id)
          id = scope.pick(:id) || raise(Patients::Denied)
          scope = scope.where(id: id)
          guarded = buyer_session(VersionedSession) do |buyer, identity|
            with_target(scope, parent, buyer, identity) do |order|
              raise InvalidAppointmentResult unless order.lock_version == body.fetch("version")
              raise InvalidAppointmentResult unless checkout || order.payment_no
            end
          end

          # No outer transaction: the original service commits its attempt
          # before contacting the channel, and owns query/close reconciliation.
          service = ::Appointments::Payment.new(guarded)
          result = checkout ? service.checkout!(id, client_ip: request.remote_ip) : service.query!(id)
          session.transaction do |buyer, identity|
            with_target(scope, parent, buyer, identity) do |order|
              raise InvalidAppointmentResult unless result.is_a?(Hash) && order.payment_no
              fields = checkout ? checkout_fields!(order, result) :
                query_fields!(order, result).merge(retry_eligible: service.retry_eligible == true && order.payment_open?)
              ActiveSupport::JSON.encode(fields.merge(number: number, segment_number: segment, version: order.lock_version,
                amount_due: order.amount_due, expires_at: appointment_time!(order.expires_at)))
            end
          end
        end
      rescue IntegrationSettings::ConfigurationError, ::Appointments::Intake::Invalid, Marketing::Error,
          Points::Error, Memberships::Error, ActiveRecord::RecordInvalid,
          ActiveRecord::RecordNotUnique, HttpConnection::Unavailable, ActionDispatch::RemoteIp::IpSpoofAttackError
        render_error(:conflict, "appointment_payment_unavailable", "暂时无法办理，请刷新原预约后核对")
      end

      def supplements(parent, segment)
        Order.for_parents(parent.id).where(user_id: @user.id, order_no: segment).where(parent.attributes.except("id"))
          .where("jsonb_typeof(details->'parent_order_id') = 'number'")
          .where("checkout->>'choice' = 'overtime' AND jsonb_typeof(checkout->'parent_id') = 'number' AND checkout->>'parent_id' = ?", parent.id.to_s)
      end

      def with_target(scope, parent, buyer, identity)
        raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id && identity.last_sign_in_at
        Receiver.locked(scope) do |order|
          if order.supplement?
            raise Patients::Denied unless Order.appointments.where(user_id: buyer.id).exists?(parent.attributes) &&
              order.checkout.dig("agreement", "buyer", "id") == buyer.id &&
              order.checkout.dig("agreement", "plan", "payable") == order.amount_due
          end
          verify_payer!(order, identity) if order.payment_no
          raise InvalidAppointmentResult unless appointment_integer?(order.lock_version) && appointment_integer?(order.amount_due, 1) &&
            order.checkout.is_a?(Hash) && order.checkout["payable"] == order.amount_due && order.expires_at
          yield order
        end
      end

      def verify_payer!(order, identity)
        data = order.payment
        raise Patients::Denied unless data["identity_id"] == identity.id && data["app_id"] == @app.id &&
          data["appid"] == @app.appid && data["payer_id"] == identity.openid
        raise InvalidAppointmentResult unless Payments::NUMBER.match?(order.payment_no) && data["channel"] == "wechat" &&
          SIGN_TYPES.key?(data["version"])
      end

      def checkout_fields!(order, result)
        params = result[:payment_params]
        payment = order.payment
        raise InvalidAppointmentResult unless result[:payment_no] == order.payment_no && result[:expires_at] == order.expires_at &&
          order.payment_open? && payment["prepay_attempted"] == true && payment["prepay_id"].is_a?(String) &&
          payment["prepay_id"].match?(/\A[A-Za-z0-9_-]{1,128}\z/) && Time.iso8601(payment.fetch("prepay_expires_at")).future? &&
          params.is_a?(Hash) && params.keys.sort == PARAMS && params.values.all? { |v| v.is_a?(String) && v.present? } &&
          params["package"] == "prepay_id=#{payment['prepay_id']}" && params["signType"] == SIGN_TYPES.fetch(payment["version"]) &&
          params["timeStamp"].match?(/\A[1-9]\d{0,15}\z/) && params["nonceStr"].match?(/\A[0-9a-f]{32}\z/) &&
          valid_signature_format?(params)
        { payment_params: params.slice(*PARAMS) }
      end

      def valid_signature_format?(params)
        return params["paySign"].match?(/\A[A-F0-9]{64}\z/) if params["signType"] == "HMAC-SHA256"

        Base64.strict_decode64(params["paySign"]).bytesize == 256
      end

      def query_fields!(order, result)
        paid = order.reported_paid
        review = order.payment_review?
        expected = { status: order.status, payment_status: order.payment_status, paid_at: order.paid_at,
          payable: order.amount_due, paid: paid, expires_at: order.expires_at, review: review }
        raise InvalidAppointmentResult unless result == expected && Order::STATES.key?(order.status) &&
          order.payment_status.in?(%w[unpaid paying paid closed]) && (paid.nil? || appointment_integer?(paid)) &&
          consistent_receipt?(order, paid)
        { status: order.status, payment_status: order.payment_label_key, paid: paid,
          paid_at: (appointment_time!(order.paid_at) if order.paid_at), review: review,
          extension_review: order.supplement? && order.details["extension_state"] == "review" }
      end

      def consistent_receipt?(order, paid)
        return order.paid_at.nil? && !paid&.positive? unless order.payment_status == "paid"

        data = order.payment
        paid == order.amount_due && data["paid_cents"] == paid && order.paid_at &&
          order.paid_at == Time.iso8601(data.fetch("paid_at")) && Payments::PROVIDER_NUMBER.match?(data["transaction_no"])
      end
    end
  end
end
