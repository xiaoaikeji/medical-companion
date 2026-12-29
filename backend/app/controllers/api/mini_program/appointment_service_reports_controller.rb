module Api
  module MiniProgram
    class AppointmentServiceReportsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      def read = open_report(photo: false)
      def photo = open_report(photo: true)

      private

      def open_report(photo:)
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["Last-Modified"] = Time.current.httpdate
        body = appointment_json!
        if photo
          appointment_fields!(body, "position")
          raise InvalidAppointmentInput unless appointment_integer?(body["position"], 1)
        else
          appointment_fields!(body)
        end
        number = request.path_parameters[:number]
        raise Patients::Denied unless appointment_number?(number)
        id = Order.appointments.where(order_no: number, user_id: @user.id).pick(:id) || raise(Patients::Denied)
        encoded = Order.transaction(requires_new: true) do
          result = ::Appointments::Completion.service_report(buyer_session, id, version: body["version"], position: body["position"])
          raise InvalidAppointmentResult unless result[:number] == number && result[:version] == body["version"]
          ActiveSupport::JSON.encode(result)
        end
        raise InvalidAppointmentResult unless encoded.is_a?(String)
        render json: encoded
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_service_report", "请核对原单版本和工作报告图片位置")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidAppointmentResult, Catalog::Error, Payments::DeliveryError, ActiveRecord::Deadlocked,
          ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError, JSON::GeneratorError
        render_error(:conflict, "service_report_unavailable", "请刷新原单后重新核对工作报告")
      end
    end
  end
end
