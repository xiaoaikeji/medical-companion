module Api
  module MiniProgram
    # A buyer can recheck an existing charge, never prepare a payment, report
    # an outcome or close a purchase. Only the configured receiver settles it.
    class PurchasePaymentsController < BaseController
      wrap_parameters false

      class InvalidInput < StandardError; end
      class Unavailable < StandardError; end
      Snapshot = Data.define(:fields, :reference, :check)
      MAX = AccountPagination::MAX_SAFE_INTEGER
      SALES = %w[reserved paid retired refunded closed].freeze

      def fees
        return head :not_found unless Memberships.policy == PeizhenMemberships
        query(MembershipRecord.fees, BusinessNumber::FORMAT)
      end

      def passes
        return head :not_found unless Marketing.plans == PeizhenMarketing
        query(PassPurchase.all, PassPurchasesController::NUMBER_PATTERN)
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:payment.*|paySign|nonceStr|package|transaction.*|payer_id|mch_id|merchant_id|identity_id)\z/i ])
        super
      end

      def query(scope, pattern)
        id = Directory.id(request.path_parameters[:id])
        raise Patients::Denied unless id&.between?(1, MAX)
        @scope = scope.where(id: id, number: number!(pattern), user_id: @user.id, app_id: @app.id)
        @session = buyer_session
        initial = read
        final = initial.check ? recheck(initial.reference) : initial
        render json: final.fields
      rescue InvalidInput, JSON::ParserError
        render_error(:bad_request, "invalid_purchase_payment", "请核对原购买单号")
      rescue Patients::Denied, ActiveRecord::RecordNotFound, Marketing::Denied, Memberships::Denied
        with_current_user { head :not_found }
      rescue Unavailable, Payments::Error, Memberships::Error, Points::Error, Marketing::Error, Catalog::Error,
          IntegrationSettings::ConfigurationError, WechatPaySettings::Invalid, HttpConnection::Unavailable,
          ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid, ActiveRecord::Deadlocked,
          ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ArgumentError, KeyError, TypeError
        render_error(:conflict, "purchase_payment_unavailable", "暂时无法核实，请稍后查看原购买记录")
      end

      def number!(pattern)
        raise InvalidInput unless request.query_string.empty? && request.media_type == "application/json"
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        unless body.is_a?(Hash) && body.keys == [ "number" ] && body["number"].is_a?(String) && pattern.match?(body["number"])
          raise InvalidInput
        end
        body["number"]
      end

      # Use the existing checkout mutex. The buyer and original payer are
      # verified again both sides of I/O, with no row lock spanning the call.
      def recheck(reference)
        number = reference.first
        Payments::OrderLock.try_synchronize(:checkout, number) do
          current = read(reference)
          next current unless current.check
          raise Unavailable unless Rails.application.config.x.payments.receiver == ::Appointments::PaymentReceiver

          result = Payments.new.query(number)
          final = read(reference)
          raise Unavailable unless result[:kind] == :payment && result[:payment_no] == number
          if final.check && !result[:state].in?(%w[NOTPAY USERPAYING])
            raise Unavailable
          end
          # USERPAYING may still complete. Only a confirmed unpaid charge that
          # is still open may be collected again, on the original number.
          if result[:state] == "NOTPAY" && final.check && final.fields[:state].in?(%w[paying reserved])
            next final.with(fields: final.fields.merge(retry_allowed: true))
          end
          final
        end || raise(Unavailable)
      end

      def read(expected = nil)
        @session.transaction do |user, identity|
          raise Patients::Denied unless user.id == @user.id && identity.id == @identity.id && identity.last_sign_in_at
          PeizhenCheckout.verify!(user, identity.app)
          row = @scope.lock("FOR SHARE NOWAIT").take!
          raise Unavailable if row.is_a?(PassPurchase) && !row.snapshot.is_a?(Hash)
          raise Unavailable unless amount?(row.payable) && row.payment.is_a?(Hash)
          deadline = row.is_a?(MembershipRecord) ? verify_fee!(row, identity) : verify_pass!(row)
          reference = payment_reference!(row, identity, deadline)
          raise Unavailable if expected && reference != expected
          state = state_for(row, deadline)
          check = reference.present? && state.in?(%w[paying reserved]) && row.payment["prepay_attempted"] == true &&
            row.payment["prepay_outcome"] != "rejected"
          if check && (deadline.past? || row.payment["closing"] || row.payment["prepay_outcome"].in?(%w[unknown in_flight in_flight_order_found]))
            state = "reconcile"
          end
          # Without a channel query, only a record showing nothing was ever sent
          # permits collection. A paying or reserved status alone never does.
          retry_allowed = row.payment["prepay_attempted"] != true && collectable?(row, state, deadline)
          fields = { id: row.id, number: row.number, state: state, due: row.payable, retry_allowed: retry_allowed }
          Snapshot.new(fields, reference, check)
        end
      end

      # Mirrors the states and deadline that checkout accepts.
      def collectable?(row, state, deadline)
        open = row.is_a?(MembershipRecord) ? %w[created paying] : %w[reserved]
        state.in?(open) && row.payable.positive? && deadline.present? && deadline.future? && !row.payment["closing"]
      end

      def amount?(value) = value.is_a?(Integer) && value.between?(0, MAX)

      def verify_fee!(row, identity)
        data = row.data
        raise Unavailable unless row.fee.is_a?(Hash) && data.is_a?(Hash) && MembershipPurchasesController::STATES.include?(row.state)
        raise Patients::Denied unless row.fee["identity_id"].eql?(identity.id) && data["appid"] == @app.appid
        event = MembershipEvent.find_by(user_id: @user.id, number: row.number, action: "confirm")
        offer = data.except("previous", "appid", "covered")
        unless event && event.details.is_a?(Hash) && event.details["input"].eql?({ "offer" => offer, "appid" => @app.appid }) &&
            event.details["before"] == data["previous"] && row.fee["confirmation"].present? &&
            amount?(data["credit"]) && amount?(data["price"]) && data["price"].positive? &&
            row.cents == data["price"] - data["credit"] && data["due"].eql?(row.cents) &&
            data["covered"] == row.cents.zero? && Time.iso8601(row.fee.fetch("confirmed_at")) == row.created_at
          raise Unavailable
        end
        row.expires_at
      end

      def verify_pass!(row)
        terms = row.snapshot
        raise Unavailable unless terms.is_a?(Hash) && SALES.include?(row.state)
        event = row.marketing_events.find_by(kind: "plan", action: "reserve", app: @app, user: @user, number: row.number)
        price, discount, offset = terms.fetch("price"), terms.fetch("discount", 0), terms.fetch("offset", 0)
        unless event && event.facts.is_a?(Hash) && event.facts["offer"].eql?(row.marketing_offer_id) &&
            event.facts["expected"].eql?(terms.except("hold_id", "payment_deadline")) &&
            [ price, discount, offset ].all? { |amount| amount?(amount) } && price - discount - offset == row.payable
          raise Unavailable
        end
        if terms["payment_deadline"]
          deadline = Time.iso8601(terms.fetch("payment_deadline"))
          raise Unavailable unless deadline.as_json == event.facts["deadline"]
          deadline
        end
      end

      def payment_reference!(row, identity, deadline)
        payment = row.payment
        return if row.payment_no.nil? && payment.empty?
        unless payment.values_at("identity_id", "app_id", "appid", "payer_id").eql?([ identity.id, @app.id, @app.appid, identity.openid ])
          raise Patients::Denied
        end
        other = row.is_a?(MembershipRecord) ? PassPurchase : MembershipRecord
        unless row.payment_no.is_a?(String) && Payments::NUMBER.match?(row.payment_no) && row.payable.positive? &&
            deadline && deadline > row.created_at && !Order.exists?(payment_no: row.payment_no) && !other.exists?(payment_no: row.payment_no) &&
            payment["channel"] == "wechat" && payment["version"].in?(%w[v2 v3]) && payment["mch_id"].is_a?(String) && payment["mch_id"].present? &&
            payment["config_ref"].is_a?(String) && /\A[a-f0-9]{64}\z/.match?(payment["config_ref"]) &&
            [ true, false ].include?(payment["prepay_attempted"])
          raise Unavailable
        end
        if payment["prepay_attempted"]
          raise Unavailable unless payment["prepay_attempt"].is_a?(String) && payment["prepay_attempt"].present? &&
            payment["prepay_outcome"].in?(%w[accepted unknown in_flight in_flight_order_found rejected])
        end
        [ row.payment_no, row.payable, deadline, *payment.values_at("version", "mch_id", "config_ref", "prepay_attempt") ]
      end

      def state_for(row, deadline)
        payment = row.payment
        return "reconcile" if payment["issue"].present? || row.state == "reconcile"
        if row.state.in?(%w[created reserved paying closed])
          raise Unavailable unless row.paid.nil? && row.paid_at.nil? && row.refunded.eql?(0) && row.refund_status == "none"
          return "reconcile" if payment["transaction_no"] || payment["paid_at"] || payment["paid_cents"] || payment["verified"]
          raise Unavailable if (row.state == "created" && row.payment_no) || (row.state == "paying" && !row.payment_no)
          return row.state
        end

        return "reconcile" unless row.paid.eql?(row.payable)
        if row.is_a?(MembershipRecord)
          MembershipFees::Plan.verify_source!(row)
        else
          settled = row.marketing_events.find_by(kind: "plan", action: "settle", user: @user, number: row.number)
          return "reconcile" unless settled && settled.facts.is_a?(Hash) && settled.facts.values_at("outcome", "id", "cents").eql?([ "paid", row.id, row.payable ]) &&
            settled.pass_card_id && PassCard.exists?(id: settled.pass_card_id, pass_purchase_id: row.id)
        end
        return row.state if row.payable.zero?
        unless row.payment_no && payment["prepay_attempted"] && payment["verified"] == true && payment["trade_state"] == "SUCCESS" &&
            payment["paid_cents"].eql?(row.payable) && payment["transaction_no"].is_a?(String) &&
            Payments::PROVIDER_NUMBER.match?(payment["transaction_no"]) && row.paid_at&.between?(row.created_at, deadline) &&
            row.paid_at == Time.iso8601(payment.fetch("paid_at"))
          return "reconcile"
        end
        row.state
      end
    end
  end
end
