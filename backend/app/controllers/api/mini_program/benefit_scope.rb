module Api
  module MiniProgram
    # These are buyer projections only. Ownership is resolved again on the
    # current login under the same locks used by checkout.
    module BenefitScope
      class InvalidScope < StandardError; end
      class InvalidQuery < StandardError; end
      class UnavailableArea < StandardError; end

      private

      def read_scope(*keys)
        query = request.query_parameters
        unless request.raw_post.to_s.empty? && request.request_parameters.empty? &&
            (query.keys - keys).empty? && request.query_string.split("&", -1).size == query.size
          raise InvalidQuery
        end

        result = buyer_session.transaction do |user, identity|
          raise Patients::Denied unless user.id == @user.id && identity.id == @identity.id
          yield(query)
        end
        render json: result
      rescue InvalidQuery
        render_error(:bad_request, "invalid_query", "请核对查询条件")
      rescue UnavailableArea
        render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择")
      rescue Patients::Denied
        with_current_user { head :not_found }
      rescue InvalidScope, Marketing::Error, Memberships::Error, Catalog::Error, ActiveRecord::LockWaitTimeout,
          ActiveRecord::Deadlocked, KeyError, TypeError, ArgumentError
        render_error(:conflict, "benefit_scope_unavailable", "暂时无法核实适用范围，请稍后重试")
      end

      def scope_id!(raw)
        id = Directory.id(raw) if raw.is_a?(String)
        raise InvalidQuery unless scope_count?(id)
        id
      end

      def scope_count?(value) = value.is_a?(Integer) && value.between?(1, AccountPagination::MAX_SAFE_INTEGER)
      def scope_name?(value) = value.is_a?(String) && value.present?
    end
  end
end
