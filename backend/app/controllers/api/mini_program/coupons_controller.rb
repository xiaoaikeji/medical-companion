module Api
  module MiniProgram
    class CouponsController < BaseController
      include AccountPagination
      wrap_parameters false

      SCOPES = %w[all items category plans].freeze
      STATUSES = %w[available future expired held used replaced].freeze

      class InvalidCoupon < StandardError; end

      def index
        return head :not_found unless Marketing.enabled?("coupon")

        scope = Coupon.select(:id, :state, :starts_at, :expires_at, :snapshot)
        render_account_page(scope, "优惠券列表") do |page|
          now = Time.current
          page.map { |row| serialize(row, now) }
        end
      rescue InvalidCoupon
        render_error(:conflict, "coupon_unavailable", "优惠券信息异常，请稍后重试")
      end

      private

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
