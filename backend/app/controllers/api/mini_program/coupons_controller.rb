module Api
  module MiniProgram
    class CouponsController < BaseController
      wrap_parameters false

      PAGE_SIZE = 20
      MAX_SAFE_INTEGER = 9_007_199_254_740_991
      SCOPES = %w[all items category plans].freeze
      STATUSES = %w[available future expired held used replaced].freeze

      class InvalidCoupon < StandardError; end

      def index
        return head :not_found unless Marketing.enabled?("coupon")

        query = request.query_parameters
        if (query.keys - [ "before_id" ]).any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "优惠券列表查询参数无效")
        end

        before_id = parse_before_id(query)
        return render_error(:bad_request, "invalid_query", "优惠券列表查询参数无效") if before_id == :invalid

        result = with_current_user do
          scope = Coupon.where(user_id: @user.id)
            .select(:id, :state, :starts_at, :expires_at, :snapshot)
            .order(id: :desc)
          scope = scope.where("id < ?", before_id) if before_id
          rows = scope.limit(PAGE_SIZE + 1).to_a
          has_more = rows.size > PAGE_SIZE
          page_rows = rows.first(PAGE_SIZE)
          now = Time.current
          {
            items: page_rows.map { |row| serialize(row, now) },
            next_before_id: (page_rows.last.id if has_more)
          }
        end

        render json: result
      rescue InvalidCoupon
        render_error(:conflict, "coupon_unavailable", "优惠券信息异常，请稍后重试")
      end

      private

      def parse_before_id(query)
        return nil unless query.key?("before_id")

        raw = query["before_id"]
        return :invalid unless raw.is_a?(String) && /\A[1-9]\d{0,15}\z/.match?(raw)

        id = Directory.id(raw)
        return :invalid unless id.is_a?(Integer) && id.positive? && id <= MAX_SAFE_INTEGER

        id
      end

      def serialize(row, now)
        snap = row.snapshot
        raise InvalidCoupon unless row.id.is_a?(Integer) && row.id.positive? && row.id <= MAX_SAFE_INTEGER
        raise InvalidCoupon unless snap.is_a?(Hash)

        name = snap["name"]
        minimum = snap["minimum"]
        discount = snap["discount"]
        scope = snap["scope"]
        points = snap["points"]
        status = row.status(now)
        starts_at = row.starts_at&.utc&.iso8601(3)
        expires_at = row.expires_at&.utc&.iso8601(3)

        raise InvalidCoupon unless name.is_a?(String) && name.present?
        raise InvalidCoupon unless minimum.is_a?(Integer) && minimum >= 0 && minimum <= MAX_SAFE_INTEGER
        raise InvalidCoupon unless discount.is_a?(Integer) && discount.positive? && discount <= MAX_SAFE_INTEGER
        raise InvalidCoupon unless SCOPES.include?(scope)
        raise InvalidCoupon unless points == true || points == false
        raise InvalidCoupon unless STATUSES.include?(status)
        raise InvalidCoupon unless starts_at && expires_at && starts_at < expires_at

        {
          id: row.id,
          name: name,
          minimum: minimum,
          discount: discount,
          scope: scope,
          points: points,
          status: status,
          starts_at: starts_at,
          expires_at: expires_at
        }
      end
    end
  end
end
