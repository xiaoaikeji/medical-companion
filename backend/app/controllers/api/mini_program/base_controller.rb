module Api
  module MiniProgram
    class BaseController < ActionController::API
      include DemoSubmissionGuard

      before_action :load_app
      before_action :check_app_access
      before_action :require_session

      rescue_from MiniProgramRole::Changed do
        render_error(:conflict, "role_changed", "身份已变化，请重新进入")
      end
      rescue_from MiniProgramRole::Unavailable do
        render_error(:conflict, "role_unavailable", "暂时无法核实当前身份")
      end

      rescue_from MiniProgramSession::Expired do
        render_error(:unauthorized, "session_expired", "请重新登录")
      end
      rescue_from MiniProgramLogin::Disabled, with: :app_disabled
      rescue_from MiniProgramLogin::AccountDisabled do
        render_error(:forbidden, "account_disabled", "账号已停用")
      end
      rescue_from MiniProgramLogin::IdentityConflict do
        render_error(:conflict, "identity_conflict", "微信身份关联冲突，请联系客服")
      end
      rescue_from Wechat::MiniProgramLoginClient::MissingCode do |error|
        render_error(:bad_request, "code_invalid", error.message)
      end
      rescue_from MiniProgramLogin::SharingChanged, Wechat::Error, HttpConnection::Unavailable do |error|
        render_error(:service_unavailable, "wechat_unavailable", error.message)
      end
      rescue_from Wechat::BaseClient::Rejected do |error|
        if error.invalid_code?
          render_error(:unprocessable_content, "code_invalid", "微信凭证已失效，请重试")
        else
          render_error(:bad_gateway, "wechat_rejected", error.message)
        end
      end

      private

      def demo_read_action?
        controller_name == "sessions"
      end

      def reject_demo_submission
        return head :no_content if controller_name == "entry_scenes"

        code = "demo_submission_blocked"
        render_error(:unprocessable_content, code, StarterDemo::MESSAGE)
      end

      def load_app
        response.headers["Cache-Control"] = "no-store"
        @app = App.wechat_mini_programs.find_by!(appid: params[:appid])
      end

      def check_app_access
        app_disabled unless @app.accessible?
      end

      def app_disabled
        render json: @app.slice(:provider, :appid).merge(status: "disabled"), status: :forbidden
      end

      def session_token
        request.authorization.to_s[/\ABearer ([^\s]+)\z/i, 1]
      end

      def session_credential
        MiniProgramSession.new(@app, session_token)
      end

      def role_version = request.headers["X-Role-Version"]

      def buyer_session(type = MiniProgramRole::BuyerSession, &block)
        type.new(app: @app, token: session_token, role_version: role_version, &block)
      end

      def require_session(lock: false)
        @identity = session_credential.identity(lock: lock)
        raise MiniProgramSession::Expired unless @identity
        @user = @identity.user
        MiniProgramLogin.check_account!(@identity, @user)
        if controller_name.start_with?("appointment") ||
            controller_name.in?(%w[patients patient_actions favorites people people_catalog catalog_views staff_applications purchase_payments membership_benefits]) ||
            (action_name == "show" && controller_name.in?(%w[coupons pass_cards]))
          MiniProgramRole.check_buyer!(@identity, session_token, role_version)
        end
      end

      # The session or application may have changed while an external call or upload was in flight.
      def with_current_user
        UserApp.transaction do
          @app.lock!("FOR SHARE")
          raise MiniProgramLogin::Disabled unless @app.accessible?
          require_session(lock: true)
          yield
        end
      end

      def render_profile
        profile = @user.account_profile
        if @user.avatar_url.to_s.start_with?("/api/avatars/")
          profile[:avatar_url] = request.base_url + @user.avatar_url
        end
        render json: profile
      end

      def visit_context
        params.permit(:launch_scene, :channel_scene, :scene, :entry_id, :device_model, :operating_system, :device_platform).to_h
      end

      def render_error(status, code, message)
        render json: { code: code, message: message }, status: status
      end
    end
  end
end
