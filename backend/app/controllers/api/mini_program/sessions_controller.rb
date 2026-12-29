module Api
  module MiniProgram
    class SessionsController < BaseController
      skip_before_action :require_session
      skip_before_action :check_app_access, only: :destroy
      rate_limit to: 180, within: 1.minute, only: :create,
        by: -> { "#{@app.id}:#{IpLocation.client_address(request)}" },
        with: -> {
          response.set_header("Retry-After", "60")
          render_error(:too_many_requests, "rate_limited", "登录请求过于频繁，请在一分钟后重试")
        }

      rescue_from BusinessReferences::LookupError, ActiveRecord::RecordNotDestroyed, ActiveRecord::InvalidForeignKey do
        render_error(:service_unavailable, "identity_unavailable", "暂时无法核实账号关联，请稍后重试")
      end

      rescue_from AccountHandover::Registration::Required do |error|
        render json: { code: "registration_required", message: "原账号已注销，请本人确认重新注册",
          confirmation: error.confirmation }, status: :conflict
      end

      def create
        render json: MiniProgramLogin.new(@app).call(params[:code], context: visit_context, ip: IpLocation.from_request(request)), status: :created
      end

      def destroy
        session_credential.revoke!
        head :no_content
      end
    end
  end
end
