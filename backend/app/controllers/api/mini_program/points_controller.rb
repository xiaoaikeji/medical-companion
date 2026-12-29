module Api
  module MiniProgram
    class PointsController < BaseController
      wrap_parameters false

      def show
        return head :not_found unless Points.enabled?

        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "积分查询不接受查询条件")
        end

        available = with_current_user do
          value = Points::AccountPage.read([ @user.id ]).fetch(@user.id).fetch("available")
          raise Points::Mismatch unless value.is_a?(Integer) && value >= 0

          value
        end

        render json: { available: available }
      rescue Points::Mismatch
        render_error(:conflict, "points_mismatch", "积分账目异常，请稍后重试")
      end
    end
  end
end
