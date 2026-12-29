module Api
  module MiniProgram
    class AppointmentCoordinationsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Coordination = ::Appointments::Coordination
      ANSWERS = { "agree" => "agreed", "decline" => "declined", "reselect" => "reselect" }.freeze

      def receipt
        submit_coordination do |session, id, body|
          appointment_fields!(body)
          offer = Coordination.receive!(session, id, version: body["version"]).to_h
          raise InvalidAppointmentResult unless appointment_integer?(offer[:price], 1) && offer.fetch(:amount_due).nil?
          appointment_receipt!(id, offer).merge(offer.slice(:price, :amount_due))
        end
      end

      def answer
        submit_coordination do |session, id, body|
          decision, duplicates = appointment_answer!(body, ANSWERS.keys)
          row = Coordination.respond!(session, id, version: body["version"], decision: decision, confirmed_duplicates: duplicates)
          verify_appointment_duplicates!(id, duplicates)
          state = row.coordination["state"]
          raise InvalidAppointmentResult unless row.id == id && state == ANSWERS.fetch(body["decision"])
          if decision == :decline
            raise InvalidAppointmentResult unless row.status == "cancelled" && row.payment_status == "closed" && row.paid.zero?
          else
            raise InvalidAppointmentResult unless Coordination.open?(row)
          end
          { version: row.lock_version, state: state }
        end
      end

      private

      def submit_coordination(&block)
        submit_appointment(invalid: "invalid_coordination", unavailable: "coordination_unavailable", &block)
      end
    end
  end
end
