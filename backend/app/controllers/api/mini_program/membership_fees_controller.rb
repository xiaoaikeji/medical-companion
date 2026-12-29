module Api
  module MiniProgram
    # The generic membership endpoints and their outstanding confirmations
    # belong to a different ledger. Only verified fee purchases appear here.
    class MembershipFeesController < BaseController
      wrap_parameters false
      class InvalidInput < StandardError; end
      class Unavailable < StandardError; end

      def quote
        with_purchase("target") do |session, target|
          raise InvalidInput unless target.match?(/\A[a-zA-Z0-9_.-]{1,100}\z/)

          # The existing service first applies earned (free) promotions.
          quote = MembershipFees::Purchase.quote(session, target)
          offer = quote.except("ticket")
          validate_offer!(offer, target)
          raise Unavailable unless quote["ticket"].is_a?(String) && quote["ticket"].present?

          token = cipher.encrypt_and_sign(quote, purpose: purpose, expires_in: 15.minutes)
          raise Unavailable if token.bytesize > 8192

          { offer: offer.slice("target", "title", "mode", "price", "credit", "due"), confirmation: token }
        end
      end

      def create
        with_purchase("confirmation") do |session, token|
          raise InvalidInput if token.blank? || token.bytesize > 8192

          quote = cipher.decrypt_and_verify(token, purpose: purpose) || raise(Unavailable)
          validate_offer!(quote, quote.fetch("target"))
          PurchasePaymentChannel.for!(@identity) if quote.fetch("due").positive?
          purchase = MembershipFees::Purchase.confirm!(session, ticket: quote.fetch("ticket"))
          receipt!(purchase, quote.except("ticket"))
        end
      end

      private

      def with_purchase(field)
        return head :not_found unless Memberships.policy == PeizhenMemberships
        value = input!(field)
        session = buyer_session
        encoded = session.transaction do |user, identity|
          raise Patients::Denied unless user.id == @user.id && identity.id == @identity.id

          @identity = identity

          # Keep the owner's locks through ticket expiry checks, the service's
          # own ticket verification, receipt readback and response encoding.
          ActiveSupport::JSON.encode(yield(session, value))
        end
        render json: encoded
      rescue PurchasePaymentChannel::Unavailable
        render_error(:conflict, "purchase_payment_unavailable", "暂时无法支付会费，请稍后再试")
      rescue InvalidInput
        render_error(:bad_request, "invalid_membership_purchase", "请核对会员购买内容")
      rescue Patients::Denied
        with_current_user { render_unavailable }
      rescue Unavailable, Memberships::Error, Marketing::Error, Catalog::Error, ActiveSupport::MessageEncryptor::InvalidMessage,
          ActiveRecord::RecordNotFound, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError,
          KeyError, TypeError, ArgumentError, JSON::GeneratorError
        render_unavailable
      end

      def render_unavailable
        render_error(:conflict, "membership_purchase_unavailable", "请核对会员报价及原购买记录")
      end

      def input!(field)
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        data = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless data.is_a?(Hash) && data.keys == [ field ] && data[field].is_a?(String)
        data[field]
      rescue JSON::ParserError
        raise InvalidInput
      end

      def cipher
        secret = Rails.application.key_generator.generate_key("mini-program membership fee confirmation v1", 32)
        ActiveSupport::MessageEncryptor.new(secret, cipher: "aes-256-gcm", serializer: :json, url_safe: true)
      end

      def purpose = [ "membership-fees", @app.id, @identity.id, @user.id, role_version ].compact.join("/")

      def validate_offer!(offer, target)
        title, mode, price, credit, due = offer.values_at("title", "mode", "price", "credit", "due")
        raise Unavailable unless offer["target"] == target && title.is_a?(String) && title.present? &&
          %w[difference full].include?(mode) && [ price, credit, due ].all? { |n| n.is_a?(Integer) && n.between?(0, AccountPagination::MAX_SAFE_INTEGER) } &&
          price.positive? && price - credit == due && (mode == "difference" || credit.zero?)
      end

      def receipt!(purchase, offer)
        row = MembershipRecord.fees.lock.find_by!(id: purchase.id, app: @app, user: @user)
        event = MembershipEvent.find_by!(user: @user, action: "confirm", number: row.number)
        raise Unavailable unless row.id.between?(1, AccountPagination::MAX_SAFE_INTEGER) && BusinessNumber::FORMAT.match?(row.number) &&
          row.fee.is_a?(Hash) && row.fee["identity_id"] == @identity.id && row.fee["confirmation"].present? &&
          Time.iso8601(row.fee.fetch("confirmed_at")) == row.created_at &&
          row.cents == offer.fetch("due") && row.data.eql?(offer.merge("appid" => @app.appid, "previous" => event.details.fetch("before"), "covered" => row.cents.zero?)) &&
          event.details["input"].eql?({ "offer" => offer, "appid" => @app.appid }) &&
          row.refund_status == "none" && row.refunded.zero? && row.refund == {} &&
          row.payment_no.nil? && row.payment == {} && row.paid_at.nil?

        if row.cents.zero?
          MembershipFees::Plan.verify_source!(row)
          raise Unavailable unless row.state == "active" && row.expires_at.nil? && row.fee["confirmed_at"] == row.fee["applied_at"] &&
            event.qualification == { "source" => "paid", "purchase" => row.number, "level" => offer["target"] }
        else
          raise Unavailable unless row.state == "created" && row.paid.nil? && row.expires_at&.future? &&
            event.qualification.nil? && !row.fee["applied_at"]
        end

        { id: row.id, number: row.number, title: offer["title"], state: row.state, price: offer["price"], credit: offer["credit"], due: row.cents }
      end
    end
  end
end
