module Api
  module MiniProgram
    class PublicAreasController < BaseController
      # Only an anonymous request can bypass session checks. Never downgrade an expired credential.
      skip_before_action :require_session, if: -> { action_name == "index" && request.authorization.nil? }

      rate_limit to: 600, within: 1.minute, only: :index,
        by: -> { "#{@app.id}:#{IpLocation.client_address(request)}" },
        with: -> {
          response.set_header("Retry-After", "60")
          render_error(:too_many_requests, "rate_limited", "请求过于频繁，请稍后重试")
        }

      def index
        render json: Directory::Options.new.result
      end
    end
  end
end
