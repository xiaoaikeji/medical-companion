module Api
  module MiniProgram
    class AccountCancellationsController < BaseController
      wrap_parameters false

      def progress = read { |report| report.progress }
      def check = read { |report| report.summary }

      private

      def read
        unless request.query_string.empty? && request.raw_post.to_s.empty? && request.request_parameters.empty?
          return render_error(:bad_request, "invalid_cancellation_request", "注销事项查询无需提交参数")
        end

        owner = @user.id
        encoded = ApplicationRecord.uncached do
          with_current_user do
            raise MiniProgramSession::Expired unless owner == @user.id
            # Both roles can read this account's own outstanding obligations.
            # A version from the other side of a switch is not current.
            if role_version.nil?
              MiniProgramRole.check_buyer!(@identity, session_token, nil)
            else
              role = MiniProgramRole.new(@identity, session_token, lock: true)
              role.verify!(role.state.fetch(:role), role_version)
            end
            ActiveSupport::JSON.encode(yield AccountCancellationCheck.new(@user))
          end
        end
        render json: encoded
      rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure,
          ActiveRecord::RecordNotFound, JSON::GeneratorError
        render_error(:conflict, "cancellation_unavailable", "账号状态有变化，请刷新后核对")
      end
    end
  end
end
