module Api
  module MiniProgram
    # The original cashiers own prepayment, receipt verification and settlement.
    # Their shared query path remains available for historical orders.
    class PurchaseCheckoutsController < PurchasePaymentsController
      wrap_parameters false

      class CheckedSession < MiniProgramRole::BuyerSession
        def initialize(app:, token:, role_version:, &check)
          super
          @check = check
        end

        def transaction(**options)
          super do |buyer, identity|
            @check.call(buyer, identity)
            yield buyer, identity
          end
        end
      end

      def fees
        return head :not_found unless Memberships.policy == PeizhenMemberships
        prepare(MembershipRecord.fees, BusinessNumber::FORMAT, MembershipFees::Checkout)
      end

      def passes
        return head :not_found unless Marketing.plans == PeizhenMarketing
        prepare(PassPurchase.all, PassPurchasesController::NUMBER_PATTERN, PassSales::Checkout)
      end

      private

      def prepare(scope, pattern, cashier)
        id = Directory.id(request.path_parameters[:id])
        raise Patients::Denied unless id&.between?(1, MAX)
        @scope = scope.where(id: id, number: number!(pattern), user_id: @user.id, app_id: @app.id)
        session = buyer_session(CheckedSession) { |buyer, identity| verify_purchase!(buyer, identity) }
        # Do not span channel I/O with a transaction. The original checkout
        # commits its attempt before I/O and owns recovery from uncertainty.
        transport = session.transaction { |_, identity| PurchasePaymentChannel.for!(identity, payment: @row.payment) }
        result = cashier.new(session, http: transport).checkout!(id, client_ip: request.remote_ip)
        encoded = session.transaction { ActiveSupport::JSON.encode(receipt!(result)) }
        render json: encoded
      rescue InvalidInput, JSON::ParserError
        render_error(:bad_request, "invalid_purchase_payment", "请核对原购买单号")
      rescue Patients::Denied, ActiveRecord::RecordNotFound, Marketing::Denied, Memberships::Denied
        with_current_user { head :not_found }
      rescue Unavailable, PassReservation::Unavailable, PurchasePaymentChannel::Unavailable, Payments::Error,
          Memberships::Error, Points::Error, Marketing::Error, Catalog::Error, IntegrationSettings::ConfigurationError,
          WechatPaySettings::Invalid, HttpConnection::Unavailable, ActiveRecord::RecordNotUnique,
          ActiveRecord::RecordInvalid, ActiveRecord::Deadlocked, ActiveRecord::StaleObjectError,
          ActiveRecord::LockWaitTimeout, ArgumentError, KeyError, TypeError, ActionDispatch::RemoteIp::IpSpoofAttackError,
          Faraday::Adapter::Test::Stubs::NotFound
        render_error(:conflict, "purchase_payment_unavailable", "无法准备支付，请核对原购买记录")
      end

      def verify_purchase!(buyer, identity)
        raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id && identity.last_sign_in_at
        MiniProgramRole.new(identity, session_token, lock: true).verify!("user", role_version)
        PeizhenCheckout.verify!(buyer, identity.app)
        Memberships::Rules.current(lock: true) if Memberships.enabled?
        User.lock.find(buyer.id)
        row = @scope.lock.take!
        fee = row.is_a?(MembershipRecord)
        raise Unavailable unless (fee || row.snapshot.is_a?(Hash)) && amount?(row.payable) && row.payable.positive? &&
          row.payment.is_a?(Hash) && !row.payment["closing"] && row.state.in?(fee ? %w[created paying] : %w[reserved])
        deadline = fee ? verify_fee!(row, identity) : verify_pass!(row)
        raise Unavailable unless deadline&.future? && state_for(row, deadline) == row.state
        payment_reference!(row, identity, deadline)
        PassReservation.verify!(row, identity) unless fee
        if @row
          raise Unavailable unless @row.payable == row.payable && @deadline == deadline &&
            (!@row.payment_no || @row.payment_no == row.payment_no)
        elsif row.payment["prepay_attempted"] && row.payment["prepay_outcome"] != "accepted"
          raise Unavailable
        end
        @row, @deadline = row, deadline
      end

      def receipt!(result)
        raise Unavailable unless result.is_a?(Hash) && @row.payment_no && @row.payment_no == result[:payment_no] &&
          (@row.is_a?(PassPurchase) || @row.state == "paying" && @deadline == result[:expires_at])
        payment = @row.payment
        params = result[:payment_params]
        raise Unavailable unless payment["prepay_attempted"] == true && payment["prepay_outcome"] == "accepted" &&
          payment["prepay_id"].is_a?(String) && payment["prepay_id"].match?(/\A[A-Za-z0-9_-]{1,128}\z/) &&
          Time.iso8601(payment.fetch("prepay_expires_at")).future? &&
          params.is_a?(Hash) && params.keys.sort == AppointmentPaymentsController::PARAMS &&
          params.values.all? { |v| v.is_a?(String) && v.present? } &&
          params["package"] == "prepay_id=#{payment['prepay_id']}" &&
          params["signType"] == AppointmentPaymentsController::SIGN_TYPES.fetch(payment["version"]) &&
          params["timeStamp"].match?(/\A[1-9]\d{0,15}\z/) && params["nonceStr"].match?(/\A[0-9a-f]{32}\z/) &&
          valid_signature_format?(params)
        { id: @row.id, number: @row.number, state: @row.state, due: @row.payable,
          expires_at: @deadline.utc.iso8601(3), payment_params: params }
      end

      def valid_signature_format?(params)
        return params["paySign"].match?(/\A[A-F0-9]{64}\z/) if params["signType"] == "HMAC-SHA256"
        Base64.strict_decode64(params["paySign"]).bytesize == 256
      end
    end
  end
end
