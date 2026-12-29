module Api
  module MiniProgram
    class SessionRolesController < BaseController
      wrap_parameters false

      def show = resolve
      def staff = resolve("staff")
      def user = resolve("user")

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ :role_version ])
        super
      end

      def resolve(target = nil)
        return invalid unless request.query_string.empty?
        if target
          return invalid unless request.media_type == "application/json"
          body = JSON.parse(request.raw_post, allow_duplicate_key: false)
          return invalid unless body.is_a?(Hash) && body.keys == [ "role_version" ] &&
            body["role_version"].is_a?(String) && MiniProgramRole::VERSION.match?(body["role_version"])
        else
          return invalid unless request.raw_post.to_s.empty? && request.request_parameters.empty?
        end

        result = UserApp.uncached do
          with_current_user do
            role = MiniProgramRole.new(@identity, session_token, lock: true)
            ActiveSupport::JSON.encode(target ? role.switch!(target, body.fetch("role_version")) : role.state)
          end
        end
        raise MiniProgramRole::Unavailable unless result
        render json: result
      rescue JSON::ParserError
        invalid
      rescue MiniProgramRole::Ineligible
        render_error(:forbidden, "staff_unavailable", "当前账号不能进入工作台")
      rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked, ActiveRecord::RecordInvalid, ActiveRecord::StaleObjectError, KeyError
        raise MiniProgramRole::Unavailable
      end

      def invalid
        render_error(:bad_request, "invalid_role_request", "请核对身份切换请求")
      end
    end
  end
end
