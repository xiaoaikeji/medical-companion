module Api
  module MiniProgram
    # Reuse the zero-balance form, catalogue and cross-app lock order. The
    # intent, confirmation and reservation events are deliberately separate.
    class PassReservationsController < PassCoversController
      wrap_parameters false

      def preview = purchase(false)
      def create = purchase(true)

      private

      def purchase(commit)
        return head :not_found unless Marketing.plans == PeizhenMarketing && Catalog.source == PeizhenCatalog && Catalog.policy == PeizhenCatalog
        cover_input!(commit)
        encoded = nil
        ApplicationRecord.uncached do
          ApplicationRecord.transaction(requires_new: true) do
            if commit
              lock_applications!
              Memberships::Rules.current(lock: true) if Memberships.enabled?
            end
            buyer_session.transaction do |buyer, identity|
              raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id && identity.last_sign_in_at
              MiniProgramRole.new(identity, session_token, lock: true).verify!("user", role_version)
              PeizhenCheckout.verify!(buyer, identity.app)
              @buyer, @identity = buyer, identity
              PurchasePaymentChannel.for!(identity) if commit
              encoded = ActiveSupport::JSON.encode(commit ? reserve! : preview!)
              raise ActiveRecord::Rollback unless commit
            end
          end
        end
        raise Unavailable unless encoded
        render json: encoded
      rescue InvalidInput, JSON::ParserError
        render_error(:bad_request, "invalid_pass_purchase", "请核对套餐和确认选项")
      rescue InvalidArea
        render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择")
      rescue Patients::Denied
        with_current_user { head :not_found }
      rescue PurchasePaymentChannel::Unavailable
        render_error(:conflict, "purchase_payment_unavailable", "暂时无法支付购卡款，请稍后再试")
      rescue Unavailable, Catalog::Error, Marketing::Error, Points::Error, Memberships::Error, ActiveRecord::RecordNotFound,
          ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid, ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked,
          ActiveRecord::LockWaitTimeout, ActiveRecord::SerializationFailure, KeyError, ArgumentError, TypeError, RangeError, JSON::GeneratorError
        render_error(:conflict, "pass_purchase_unavailable", "请刷新购卡记录，重新核对套餐和优惠")
      end

      def reservation_key = "purchase.#{digest([ @buyer.id, @key ])}"

      def preview!
        raise Unavailable if MarketingEvent.exists?(kind: "plan", action: "purchase", number: reservation_key)
        quote, evidence = current_quote(false)
        quote.merge(confirmation: signature(evidence, Time.current.to_i / 60))
      end

      def current_quote(commit)
        area = Area.opened.lock("FOR SHARE NOWAIT").find_by(id: @area_id) || raise(InvalidArea)
        Category.synchronize!(shared: true)
        @catalog = Directory::ServiceCatalog.new(area, cover_url: nil)
        @services = {}
        @plan = plans.lock(commit ? "FOR UPDATE" : "FOR SHARE NOWAIT").find_by(id: @id, lock_version: @version) || raise(Unavailable)
        Setting.where(key: %w[points booking]).order(:key).lock("FOR SHARE NOWAIT").load
        @coupon = buyer_coupon if @coupon_id
        raise Unavailable if commit && @coupon&.app_id != @coupon_origin

        quote = quote_for_buyer.merge(area_id: area.id)
        @price = Marketing::Passes.price(offer: @plan, user: @buyer, coupon: @coupon, use_points: @use_points)
        raise Unavailable unless quote[:due_cents].positive? && @price["due"].eql?(quote[:due_cents]) &&
          !@price.keys.intersect?(%w[hold_id payment_deadline]) && @price["coupon_id"] == @coupon_id &&
          @price.fetch("discount", 0) == quote[:discount_cents] && @price.fetch("points", 0) == quote[:points] &&
          @price.fetch("offset", 0) == quote[:offset_cents]
        if quote[:points].positive?
          book = Points::Book.read(@buyer)
          policy = Points::Settings.current
          points = [ book.revision(policy), policy.effective, book.allocate(quote[:points]) ]
        end
        @minutes = Directory.payment_minutes
        evidence = digest([ intent, quote, @price, @coupon&.snapshot, @coupon&.expires_at, points, @minutes ])
        [ quote, evidence ]
      end

      def signature(evidence, minute)
        proof = Rails.application.message_verifier("mini-program/pass-purchase-v1").generate([ evidence, minute ])
        Appointments::Checkout.fingerprint(proof)
      end

      def reserve!
        fingerprint = digest([ intent, @confirmation ])
        event = Marketing.run("plan", "purchase", app: @app, user: @buyer, number: reservation_key, request: fingerprint) do
          _, evidence = current_quote(true)
          # Confirm within the current or fourteen preceding UTC minutes.
          now = Time.current.utc.floor(6)
          unless 15.times.any? { |i| ActiveSupport::SecurityUtils.secure_compare(@confirmation, signature(evidence, now.to_i / 60 - i)) }
            raise Unavailable
          end
          order = Marketing::Passes.reserve!(offer: @plan, user: @buyer, number: purchase_number!, app: @app, version: @version,
            coupon: @coupon, use_points: @use_points, expected: @price, deadline: now + @minutes.minutes)
          raise Unavailable unless order.is_a?(PassPurchase) && order.persisted? &&
            order.snapshot.except("hold_id", "payment_deadline").eql?(@price)
          { pass_purchase: order, result: { identity_id: @identity.id, snapshot: digest(order.reload.snapshot) } }
        end
        raise Unavailable unless event.is_a?(MarketingEvent) && event.persisted?
        order = PassPurchase.lock.find_by!(id: event.reload.pass_purchase_id, user: @buyer, app: @app, marketing_offer_id: @id)
        raise Unavailable unless event.number == reservation_key && event.facts == { "request" => fingerprint } &&
          order.snapshot["version"] == @version && order.snapshot["coupon_id"] == @coupon_id &&
          order.payment_no.nil? && order.payment == {} && BusinessNumber::FORMAT.match?(order.number) && positive?(order.id)
        deadline = PassReservation.verify!(order, @identity, event: event)
        { id: order.id, number: order.number, state: order.state, due: order.payable, expires_at: deadline.utc.iso8601(3) }
      end
    end
  end
end
