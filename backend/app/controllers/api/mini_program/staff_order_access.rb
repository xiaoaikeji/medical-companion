module Api
  module MiniProgram
    module StaffOrderAccess
      include AppointmentSubmission

      private

      def staff_request
        @number, @attempt = request.path_parameters.values_at(:number, :attempt_no)
        @staff = MiniProgramRole::StaffSession.new(app: @app, token: session_token, role_version: role_version)
        result = Order.uncached { yield }
        raise InvalidAppointmentResult unless result
        render json: result
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_staff_request", "请核对本次办理内容")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidAppointmentResult, Patients::Conflict, Catalog::Error, Marketing::Error, Payments::Error, Points::Error,
          Memberships::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActiveRecord::StaleObjectError,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, TypeError, ArgumentError, KeyError, JSON::GeneratorError
        render_error(:conflict, "staff_action_unavailable", "安排或服务进度已变化，请重新核对")
      end

      def target!
        raise Patients::Denied unless appointment_number?(@number) && appointment_number?(@attempt)
        Order.appointments.where(order_no: @number, taker_id: Taker.live.where(user_id: @user.id).select(:id))
          .where.not(user_id: @user.id).select(:id).take!
      end

      def staff_text?(value) = value.is_a?(String) && value.present? && !value.include?("\0")

      def staff_time(value)
        appointment_time!(Time.iso8601(value)) if value
      end
    end
  end
end
