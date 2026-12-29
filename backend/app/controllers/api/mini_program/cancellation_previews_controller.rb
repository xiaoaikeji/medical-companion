module Api
  module MiniProgram
    # A read-only comparison of the buyer's and worker's current obligations.
    # A matching selection grants no authority to surrender benefits, write
    # an application, withdraw it, change a binding or invalidate a login.
    class CancellationPreviewsController < CouponsController
      wrap_parameters false
      class InvalidInput < StandardError; end
      class Changed < StandardError; end

      def preview = examine(false)
      def confirm = examine(true)

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:code|proof|confirmation|coupon_ids|points|reason|ticket|token)\z/i ])
        super
      end

      def examine(compare)
        selection = input!(compare)
        owner, binding = @user.id, @identity.id
        encoded = ApplicationRecord.uncached do
          with_current_user do
            raise MiniProgramSession::Expired unless @user.id == owner && @identity.id == binding
            role = MiniProgramRole.new(@identity, session_token, lock: true)
            role.verify!(role.state.fetch(:role), role_version)
            ActiveSupport::JSON.encode(report(selection))
          end
        end
        render json: encoded
      rescue InvalidInput, JSON::ParserError
        render_error(:bad_request, "invalid_cancellation_preview", "请核对注销预览和权益清单")
      rescue Changed
        render_error(:conflict, "cancellation_changed", "请重新查看注销事项和权益清单")
      rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure,
          ActiveRecord::RecordNotFound, JSON::GeneratorError, KeyError, TypeError, ArgumentError, RangeError
        render_error(:conflict, "cancellation_unavailable", "暂时无法核实账号状态，请刷新后重试")
      end

      def input!(compare)
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        return nil if !compare && body == {}
        raise InvalidInput unless compare
        selection!(body)
      end

      def selection!(body)
        raise InvalidInput unless body.is_a?(Hash) && body.keys.sort == %w[confirmation coupon_ids points]

        token, ids, points = body.values_at("confirmation", "coupon_ids", "points")
        raise InvalidInput unless token.is_a?(String) && token.match?(/\A[0-9a-f]{64}\z/) &&
          points.is_a?(Integer) && points.between?(0, MAX_SAFE_INTEGER) && ids.is_a?(Array) &&
          ids.all? { |id| id.is_a?(Integer) && id.between?(1, MAX_SAFE_INTEGER) } &&
          ids.each_cons(2).all? { |a, b| a < b }
        body
      end

      def report(selection)
        check = AccountCancellationCheck.new(@user).summary
        coupons, revision = free_coupons(check.fetch(:benefits))
        step = next_step(check, coupons)
        if step == "review_benefits"
          token = comparison(check, coupons, revision)
          step = "support" unless token
        end
        if selection
          raise Changed unless token && ActiveSupport::SecurityUtils.secure_compare(token, selection.fetch("confirmation")) &&
            selection.fetch("coupon_ids") == coupons.pluck(:id) && selection.fetch("points") == check.dig(:benefits, :available_points)
          step = "unavailable"
        end
        { check: check, next_step: step, free_coupons: coupons, confirmation: (token unless selection),
          selection_checked: !selection.nil?, submitted: false, waived: false, can_withdraw: false }
      end

      def next_step(check, coupons)
        status = check.dig(:progress, :request_status)
        return "progress" if status.in?(%w[pending review])
        return "support" unless status.in?(%w[none rejected]) && coupons
        case check[:screen]
        when "pending" then "resolve"
        when "none_seen" then "unavailable"
        when "needs_waiver" then "review_benefits"
        else "support"
        end
      end

      # Reuse the coupon list's public projection. Replacing a coupon with
      # another of the same value must invalidate the earlier comparison.
      def free_coupons(benefits)
        return unless benefits[:coupons].is_a?(Integer)
        return [ [], [] ] if benefits[:coupons].zero?
        return unless Marketing.coupons == PeizhenMarketing

        now = Time.current.floor(6)
        rows = Coupon.where(user_id: @user.id, state: "available").where("expires_at > ?", now)
          .select(:id, :source, :snapshot, :state, :starts_at, :expires_at, :updated_at).order(:id).lock("FOR SHARE NOWAIT").to_a
        return unless rows.size == benefits[:coupons] && rows.all? { |row| row.source.in?(%w[admin claim newcomer replacement]) }
        [ rows.map { |row| serialize(row, now) }, rows.map { |row| [ row.id, row.updated_at.utc.iso8601(6) ] } ]
      rescue InvalidCoupon, ArgumentError, TypeError, RangeError
        nil
      end

      # The digest is a comparison of a particular display, not a bearer
      # credential. Nothing in this controller accepts WeChat proofs.
      def comparison(check, coupons, revision)
        return unless check[:issues].all? { |item| item[:code].in?(%w[positive_points free_coupons]) }
        benefits = check.fetch(:benefits)
        book = Points::Book.read(@user)
        return unless book.held.zero? && book.net == book.available && book.available == benefits[:available_points] &&
          book.available.between?(0, MAX_SAFE_INTEGER) && (coupons.any? || book.available.positive?)
        evidence = [ @app.id, @app.appid, @identity.id, @user.id, @user.session_version, role_version,
          @user.login_profile["cancellation_request"], check, coupons, revision, book.revision(Points::Settings.current) ]
        verifier = Rails.application.message_verifier("mini-program/cancellation-benefits-v1")
        Appointments::Checkout.fingerprint(verifier.generate(Appointments::Checkout.fingerprint(evidence.to_json)))
      rescue Points::Error, KeyError, TypeError, ArgumentError, RangeError
        nil
      end
    end
  end
end
