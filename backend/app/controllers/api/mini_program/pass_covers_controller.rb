module Api
  module MiniProgram
    # Use the same public catalogue and quote as the offer page. This endpoint
    # has no cash path, payment receiver or permission to change a prior sale.
    class PassCoversController < PassOffersController
      wrap_parameters false

      def preview = process_cover(false)
      def create = process_cover(true)

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:confirmation|key)\z/i ])
        super
      end

      def process_cover(commit)
        return head :not_found unless Marketing.plans == PeizhenMarketing && Catalog.source == PeizhenCatalog && Catalog.policy == PeizhenCatalog

        cover_input!(commit)
        encoded = ApplicationRecord.uncached do
          ApplicationRecord.transaction(requires_new: true) do
            # Match Marketing.run before taking the shared session locks.
            if commit
              lock_applications!
              Memberships::Rules.current(lock: true) if Memberships.enabled?
            end
            buyer_session.transaction do |buyer, identity|
              raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id && identity.last_sign_in_at
              MiniProgramRole.new(identity, session_token, lock: true).verify!("user", role_version)
              PeizhenCheckout.verify!(buyer, identity.app)
              @buyer = buyer
              result = commit ? confirm! : quote_cover(false)
              ActiveSupport::JSON.encode(result)
            end
          end
        end
        raise Unavailable unless encoded
        render json: encoded
      rescue InvalidInput, JSON::ParserError
        render_error(:bad_request, "invalid_pass_cover", "请核对套餐和确认选项")
      rescue InvalidArea
        render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择")
      rescue Patients::Denied
        with_current_user { head :not_found }
      rescue Unavailable, Catalog::Error, Marketing::Error, Points::Error, Memberships::Error, ActiveRecord::RecordNotFound,
          ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid, ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked,
          ActiveRecord::LockWaitTimeout, ActiveRecord::SerializationFailure, KeyError, ArgumentError, TypeError, RangeError, JSON::GeneratorError
        render_error(:conflict, "pass_cover_unavailable", "请刷新购卡记录，重新核对套餐和优惠")
      end

      def cover_input!(commit)
        @id = identifier!(request.path_parameters[:id])
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash)
        fields = %w[area_id version use_points key]
        fields << "coupon_id" if body.key?("coupon_id")
        fields += %w[confirmation confirmed] if commit
        raise InvalidInput unless body.keys.sort == fields.sort

        @area_id, @version, @coupon_id, @use_points, @key, @confirmation =
          body.values_at("area_id", "version", "coupon_id", "use_points", "key", "confirmation")
        raise InvalidInput unless positive?(@area_id) && amount?(@version) && boolean?(@use_points) &&
          (!body.key?("coupon_id") || positive?(@coupon_id)) && @key.is_a?(String) && @key.match?(/\A[a-zA-Z0-9_-]{1,64}\z/)
        raise InvalidInput if commit && !(body["confirmed"] == true && @confirmation.is_a?(String) && @confirmation.match?(/\A[0-9a-f]{64}\z/))
      end

      def intent
        [ @app.id, @app.appid, @identity.id, @buyer.id, role_version, @id, @version, @area_id, @coupon_id, @use_points, @key ]
      end

      def digest(value) = Appointments::Checkout.fingerprint(value.to_json)
      def request_number = "cover.#{digest([ @buyer.id, @key ])}"

      # Coupons follow the account. Holding and spending one in a single
      # transaction can recheck the issuing app's foreign key. Take that
      # key lock before the buyer lock, in app order. This hint grants no
      # rights: buyer_coupon rechecks the owner and current eligibility.
      def lock_applications!
        @coupon_origin = Coupon.where(id: @coupon_id, user_id: @user.id).pick(:app_id) if @coupon_id
        [ @app.id, @coupon_origin ].compact.uniq.sort.each do |id|
          if id == @app.id
            @app.lock!
          else
            raise Unavailable unless App.lock("FOR KEY SHARE").find_by(id: id)
          end
        end
      end

      def quote_cover(commit)
        raise Unavailable if !commit && MarketingEvent.exists?(kind: "plan", action: "cover", number: request_number)
        area = Area.opened.lock("FOR SHARE NOWAIT").find_by(id: @area_id) || raise(InvalidArea)
        Category.synchronize!(shared: true)
        @catalog = Directory::ServiceCatalog.new(area, cover_url: nil)
        @services = {}
        @plan = plans.lock(commit ? "FOR UPDATE" : "FOR SHARE NOWAIT").find_by(id: @id, lock_version: @version) || raise(Unavailable)
        Setting.where(key: %w[points booking]).order(:key).lock("FOR SHARE NOWAIT").load
        @coupon = buyer_coupon if @coupon_id
        raise Unavailable if commit && @coupon&.app_id != @coupon_origin
        public_quote = quote_for_buyer.merge(area_id: area.id)
        raise Unavailable unless public_quote[:due_cents].zero?
        @price = Marketing::Passes.price(offer: @plan, user: @buyer, coupon: @coupon, use_points: @use_points)
        raise Unavailable unless @price["due"].eql?(0) && @price["coupon_id"] == @coupon_id && !@price.keys.intersect?(%w[hold_id payment_deadline]) &&
          @price.fetch("discount", 0) == public_quote[:discount_cents] && @price.fetch("points", 0) == public_quote[:points] &&
          @price.fetch("offset", 0) == public_quote[:offset_cents] && (@coupon || public_quote[:points].positive?)
        if public_quote[:points].positive?
          book = Points::Book.read(@buyer)
          policy = Points::Settings.current
          points = [ book.revision(policy), policy.effective, book.allocate(public_quote[:points]) ]
        end
        evidence = [ intent, public_quote, @price, @coupon&.snapshot, @coupon&.expires_at, points ]
        signed = Rails.application.message_verifier("mini-program/pass-cover-v1").generate(digest(evidence))
        public_quote.merge(confirmation: Appointments::Checkout.fingerprint(signed))
      end

      def confirm!
        # One buyer/key across applications. The original immutable ledger
        # compares origin and request, even after the last unit was sold.
        number = request_number
        fingerprint = digest([ intent, @confirmation ])
        event = Marketing.run("plan", "cover", user: @buyer, app: @app, number: number, request: fingerprint) do
          preview = quote_cover(true)
          raise Unavailable unless ActiveSupport::SecurityUtils.secure_compare(preview.fetch(:confirmation), @confirmation)
          order, card = issue!
          { pass_purchase: order, pass_card: card, result: { snapshot: digest(order.snapshot) } }
        end
        raise Unavailable unless event.is_a?(MarketingEvent) && event.persisted?
        event.reload
        raise Unavailable unless event.kind == "plan" && event.action == "cover" && event.number == number &&
          event.app_id == @app.id && event.user_id == @buyer.id && !event.actor_id && event.facts == { "request" => fingerprint }
        PassCoverReceipt.new(@buyer, @app, @id, @version, @coupon_id, @use_points).verify!(event)
      end

      def issue!
        number = purchase_number!
        # The point ledger requires a future hold deadline even when the
        # entire hold is consumed before this transaction commits.
        deadline = Time.current.utc.floor(6) + Directory.payment_minutes.minutes if @price.fetch("points", 0).positive?
        order = Marketing::Passes.reserve!(offer: @plan, user: @buyer, number: number, app: @app, version: @version,
          coupon: @coupon, use_points: @use_points, expected: @price, deadline: deadline)
        raise Unavailable unless order.is_a?(PassPurchase) && order.persisted?
        order.reload
        raise Unavailable unless order.user_id == @buyer.id && order.app_id == @app.id && order.marketing_offer_id == @id &&
          order.number == number && order.state == "reserved" && order.payment_no.nil? && order.payment == {} &&
          order.paid.nil? && order.paid_at.nil? && order.payable.eql?(0) && order.snapshot.except("hold_id", "payment_deadline").eql?(@price)
        time = Time.current.utc.floor(6)
        card = Marketing::Passes.settle!(purchase: order, outcome: "paid", cents: 0, paid_at: time)
        raise Unavailable unless card.is_a?(PassCard) && card.persisted? && order.reload.paid_at == time
        card.reload
        raise Unavailable unless card.pass_purchase_id == order.id && card.holder_id == @buyer.id && !card.gift_key && !card.pass_entries.exists?
        if @price.fetch("activation") == "first"
          days = @price["activate_days"]
          raise Unavailable unless card.activate_by == (time + days.days if days) && !card.activated_at && !card.expires_at
        else
          raise Unavailable unless !card.activate_by && card.activated_at == time && card.expires_at == time + @price.fetch("days").days
        end
        [ order, card ]
      end

      def purchase_number!
        5.times do
          number = BusinessNumber.generate
          next if Order.exists?(order_no: number) || PassPurchase.exists?(number: number) ||
            MarketingEvent.exists?(number: number) || PointOperation.exists?(operation_key: "card.#{number}")
          return number
        end
        raise Unavailable
      end
    end
  end
end
