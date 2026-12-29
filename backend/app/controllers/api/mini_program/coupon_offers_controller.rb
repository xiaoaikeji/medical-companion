module Api
  module MiniProgram
    class CouponOffersController < CouponsController
      wrap_parameters false
      class InvalidInput < StandardError; end

      def index
        return head :not_found unless Marketing.coupons == PeizhenMarketing

        render_account_rows("领券活动", ->(rows) { rows.map(&:payload) }) do |before_id, limit|
          terms = CouponClaimTerms.new(@user)
          now = Time.current
          offers = MarketingOffer.where(kind: "coupon", enabled: true)
          offers = offers.where("id < ?", before_id) if before_id
          # Filter before taking the page, including the look-ahead row.
          offers.find_each(order: :desc, batch_size: limit).lazy.filter_map do |offer|
            terms.preview!(offer, now)
          rescue Marketing::Error, Catalog::Error, InvalidCoupon, KeyError, TypeError, ArgumentError
            nil
          end.take(limit).to_a
        end
      end

      def claim
        return head :not_found unless Marketing.coupons == PeizhenMarketing
        id = Directory.id(request.path_parameters[:id])
        return head :not_found unless id && id <= MAX_SAFE_INTEGER

        input = claim_input!
        session = Patients::Session.new(app: @app, token: session_token)
        encoded = ApplicationRecord.transaction(requires_new: true) do
          # Marketing.run locks the app before the owner. Avoid upgrading
          # concurrent shared session locks on the same app to exclusive.
          @app.lock!
          Memberships::Rules.current(lock: true) if Memberships.enabled?
          session.transaction do |user, identity|
            raise Patients::Denied unless user.id == @user.id && identity.id == @identity.id
            ActiveSupport::JSON.encode(issue!(id, input.fetch("version"), input.fetch("key")))
          end
        end
        raise InvalidCoupon unless encoded
        render json: encoded
      rescue InvalidInput
        render_error(:bad_request, "invalid_coupon_claim", "请核对领券请求")
      rescue Patients::Denied
        with_current_user { head :not_found }
      rescue ActiveRecord::RecordNotFound, Marketing::Denied
        head :not_found
      rescue Marketing::Error => error
        claim_error(error)
      rescue InvalidCoupon, Catalog::Error, Memberships::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError,
          KeyError, TypeError, ArgumentError, JSON::GeneratorError
        unavailable
      end

      private

      def claim_input!
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash) && body.keys.sort == %w[key version] &&
          body["version"].is_a?(Integer) && body["version"].between?(0, MAX_SAFE_INTEGER) &&
          body["key"].is_a?(String) && body["key"].match?(/\A[a-zA-Z0-9_-]{1,64}\z/)
        body
      rescue JSON::ParserError
        raise InvalidInput
      end

      def issue!(id, version, key)
        # Keep one number across apps. The original ledger binds its first
        # origin, offer and version and rejects different facts on replay.
        number = "claim.#{Digest::SHA256.hexdigest([ @user.id, key ].to_json)}"
        events = MarketingEvent.where(kind: "coupon", action: "issue", number: number)
        offers = MarketingOffer.where(kind: "coupon")
        if events.exists?
          offer = offers.find(id)
        else
          Category.synchronize!(shared: true)
          offer = offers.lock.find(id)
          now = Time.current.floor(6)
          preview = CouponClaimTerms.new(@user).preview!(offer, now, version: version)
        end

        coupon = Marketing::Coupons.issue!(offer: offer, user: @user, app: @app, source: "claim", number: number, version: version)
        event = events.take!
        facts = { "source" => "claim", "offer" => id, "version" => version }
        raise InvalidCoupon unless coupon.is_a?(Coupon) && coupon.persisted? && event.coupon_id == coupon.id &&
          event.user_id == @user.id && event.app_id == @app.id && !event.actor_id && event.facts.eql?(facts)
        row = Coupon.lock.find_by!(id: coupon.id, user_id: @user.id, marketing_offer_id: id, app_id: @app.id,
          source: "claim", replacement_for_id: nil)
        raise InvalidCoupon unless row.snapshot.is_a?(Hash) && row.snapshot["version"].eql?(version)
        verify_new!(row, preview.snapshot, now) if preview
        serialize(row, Time.current)
      end

      def verify_new!(row, snapshot, now)
        raise InvalidCoupon unless row.snapshot.eql?(snapshot) && row.state == "available" && !row.order_number
        if snapshot.key?("days")
          raise InvalidCoupon unless row.starts_at.between?(now, Time.current) && row.expires_at == row.starts_at + snapshot["days"].days
        else
          raise InvalidCoupon unless row.starts_at == Time.iso8601(snapshot.fetch("start")) && row.expires_at == Time.iso8601(snapshot.fetch("end"))
        end
      end

      def claim_error(error)
        case error.message
        when "活动已更新，请刷新后重新确认"
          render_error(:conflict, "coupon_offer_changed", "活动已更新，请重新确认")
        when "库存不足"
          render_error(:conflict, "coupon_sold_out", "本次活动的券已领完")
        when "已达每人上限"
          render_error(:conflict, "coupon_claim_limit", "已达到本账号领取上限")
        when "领取已结束", "活动已到期"
          render_error(:conflict, "coupon_claim_closed", "本次领券已结束")
        when "编号已用于不同业务", "业务编号已使用，请按原请求重试"
          render_error(:conflict, "coupon_claim_conflict", "该请求编号已使用，请查看我的优惠券")
        when "领取尚未开始", "已停用"
          head :not_found
        else
          unavailable
        end
      end

      def unavailable
        render_error(:conflict, "coupon_unavailable", "暂时无法领券，请刷新后查看")
      end
    end
  end
end
