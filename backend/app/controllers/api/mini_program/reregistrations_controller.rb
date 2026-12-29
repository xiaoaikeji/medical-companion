module Api
  module MiniProgram
    class ReregistrationsController < BaseController
      wrap_parameters false
      skip_before_action :require_session
      rate_limit to: 180, within: 1.minute, by: -> { "#{@app.id}:#{IpLocation.client_address(request)}" },
        with: -> { render_error(:too_many_requests, "rate_limited", "登录请求过于频繁，请稍后重试") }

      class Invalid < StandardError; end

      def create
        result = AccountHandover::Registration.register!(@app, input!)
        render json: result, status: result[:session] ? :created : :ok
      rescue Invalid, JSON::ParserError
        render_error(:bad_request, "invalid_reregistration", "请重新核对本次注册")
      rescue ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActiveRecord::Deadlocked,
          ActiveRecord::SerializationFailure, ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError, Marketing::Error
        render_error(:conflict, "identity_conflict", "暂时无法核实微信身份归属，请联系客服")
      end

      private

      def input!
        raise Invalid unless request.media_type == "application/json" && request.query_string.empty? &&
          request.authorization.nil? && role_version.nil?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise Invalid unless body.is_a?(Hash) && body.keys.sort == %w[code confirm_new_account confirmation]
        code, confirmation = body.values_at("code", "confirmation")
        raise Invalid unless body["confirm_new_account"] == true && code.is_a?(String) &&
          code.bytesize.between?(1, 512) && !code.match?(/[[:space:][:cntrl:]]/) &&
          confirmation.is_a?(String) && confirmation.match?(/\A[0-9a-f]{64}\z/)
        body
      end
    end
  end
end
