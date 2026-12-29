module Api
  module MiniProgram
    class AppointmentCompletionsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      def early_agreement
        submit_completion do |session, id, version|
          saved = ::Appointments::Completion.agree_early!(session, id, version: version)
          order = Order.appointments.find(id)
          data = order.fulfillment
          agreement = data.fetch("early_agreement")
          agreed = Time.iso8601(agreement.fetch("at"))
          deadline = Time.iso8601(agreement.fetch("expected_end"))
          raise InvalidAppointmentResult unless order.status == "in_service" && saved == order.lock_version &&
            data["state"] == "started" && agreement["scope"] == data["scope"] && agreement["buyer_id"] == @user.id &&
            agreed <= Time.current && agreed < deadline

          { version: saved, state: order.status, early_agreed_at: appointment_time!(agreed), expected_end_at: appointment_time!(deadline) }
        end
      end

      def confirm
        submit_completion do |session, id, version|
          result = ::Appointments::Completion.confirm!(session, id, version: version)
          raise InvalidAppointmentResult unless result == :completed

          order = Order.appointments.find(id)
          data = order.fulfillment
          ended = Time.iso8601(data.fetch("ended_at"))
          deadline = Time.iso8601(data.fetch("review_due_at"))
          raise InvalidAppointmentResult unless order.status == "completed" && data["state"] == "completed" &&
            data["completion_method"] == "confirmed" && !data["termination"] && data["completion_submitted_at"] == data["ended_at"] &&
            order.completed_at&.between?(ended, Time.current) && deadline > order.completed_at

          { version: order.lock_version, state: order.status, completed_at: appointment_time!(order.completed_at),
            review_due_at: appointment_time!(deadline) }
        end
      end

      private

      def submit_completion
        submit_appointment(invalid: "invalid_completion", unavailable: "completion_unavailable") do |session, id, body|
          appointment_fields!(body)
          version = body.fetch("version")
          receipt = yield session, id, version
          raise InvalidAppointmentResult unless receipt[:version] > version
          receipt
        end
      end
    end
  end
end
