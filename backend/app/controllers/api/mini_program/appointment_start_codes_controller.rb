module Api
  module MiniProgram
    class AppointmentStartCodesController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      def create
        submit_appointment(invalid: "invalid_start_code_request", unavailable: "start_code_unavailable") do |session, id, body|
          appointment_fields!(body, "arrived")
          raise InvalidAppointmentInput unless body["arrived"] == true

          code = ::Appointments::Fulfillment.code(session, id, version: body["version"], arrived: true)
          raise InvalidAppointmentResult unless code.is_a?(String) && /\A[0-9]{6}\z/.match?(code)
          version = Order.appointments.where(id: id, user_id: @user.id).pick(:lock_version)
          { version: version, code: code }
        end
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        render_error(:conflict, "start_code_unavailable", "请刷新原预约后核对到场情况")
      end
    end
  end
end
