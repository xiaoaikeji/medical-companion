module Api
  module MiniProgram
    class AppointmentCancellationsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      def create
        with_appointment_request(invalid: "invalid_cancellation", unavailable: "cancellation_unavailable") do |session, scope, body, number|
          id = scope.pick(:id) || raise(Patients::Denied)
          reason, note = cancellation_input!(body)
          # Cancellation commits the closing intent before querying the payment
          # channel. Never hold our own transaction across that call.
          ::Appointments::Cancellation.request!(session, id, version: body["version"], reason: reason, note: note)
          with_current_user do
            order = scope.where(user_id: @user.id).lock("FOR SHARE").find(id)
            receipt = cancellation_receipt!(order, body["version"], reason, note)
            ActiveSupport::JSON.encode(receipt.merge(number: number, version: order.lock_version))
          end
        end
      end

      private

      def cancellation_input!(body)
        fields = body.key?("note") ? %w[reason note] : %w[reason]
        appointment_fields!(body, *fields)
        reason = body["reason"]
        raise InvalidAppointmentInput unless ::Appointments::Cancellation::REASONS.key?(reason)
        raise InvalidAppointmentInput if body.key?("note") && !body["note"].is_a?(String)
        [ reason, body["note"]&.strip.presence ]
      end

      # A cancellation receipt never proves that cash or benefits have returned.
      def cancellation_receipt!(order, version, reason, note)
        item = order.cancellation
        expected = [ "user", @user.id, version, reason, note ]
        raise InvalidAppointmentResult unless item.is_a?(Hash) && appointment_integer?(order.lock_version) &&
          order.lock_version > version && item.values_at("initiator_type", "initiator_id", "version", "reason", "note") == expected

        requested = Time.iso8601(item.fetch("requested_at"))
        raise InvalidAppointmentResult if requested > Time.current
        if order.status == "cancelled"
          closed = Time.iso8601(item.fetch("closed_at"))
          raise InvalidAppointmentResult unless closed.between?(requested, Time.current)
          { state: "cancelled", requested_at: appointment_time!(requested), closed_at: appointment_time!(closed) }
        elsif order.status == "pending_payment" && order.payment["closing"] == true && !item["closed_at"]
          { state: "closing", requested_at: appointment_time!(requested), closed_at: nil }
        else
          raise InvalidAppointmentResult
        end
      end
    end
  end
end
