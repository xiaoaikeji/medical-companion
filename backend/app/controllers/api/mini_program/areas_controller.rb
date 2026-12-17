module Api
  module MiniProgram
    class AreasController < BaseController
      wrap_parameters false

      def index
        render json: Directory::Options.new(@user).result
      end

      def select_area
        if (request.request_parameters.keys - %w[area_id]).any? || request.query_parameters.any?
          return render_error(:bad_request, "invalid_selection", "只能提交本人手选的地区")
        end

        result = with_current_user do
          area = Area.opened.lock("FOR SHARE").find_by(id: Directory.id(params[:area_id]))
          next unless area
          @user.update!(login_profile: @user.login_profile.merge("last_area_id" => area.id))
          Directory::Options.new(@user).result
        end
        return render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择") unless result

        render json: result
      end
    end
  end
end
