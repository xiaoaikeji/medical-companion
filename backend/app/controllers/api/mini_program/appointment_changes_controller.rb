module Api
  module MiniProgram
    class AppointmentChangesController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Change = ::Appointments::Change
      ANSWERS = { "agree" => %w[applied], "decline" => %w[kept review], "decline_all" => %w[kept review refund] }.freeze

      def create
        submit_change do |session, id, body|
          case body["kind"]
          when "replace"
            appointment_fields!(body, "kind", "reason")
            raise InvalidAppointmentInput unless body["reason"].is_a?(String) && body["reason"].present?
            args = { reason: body["reason"] }
          when "reschedule"
            appointment_fields!(body, "kind", "start_at")
            args = { at: requested_start!(body["start_at"]) }
          else
            raise InvalidAppointmentInput
          end
          version = Change.request!(session, id, kind: body["kind"], version: body["version"], **args)
          change_result!(id, version, %w[requested])
        end
      end

      def receipt
        submit_change do |session, id, body|
          appointment_fields!(body)
          offer = Change.receive!(session, id, version: body["version"])
          person = offer.fetch(:previous_person)
          raise InvalidAppointmentResult unless person.nil? || appointment_integer?(person, 1)
          previous = offer.fetch(:previous_start)
          appointment_receipt!(id, offer.merge(reply_due_at: offer.fetch(:due))).merge(
            previous_person: person, previous_start: appointment_time!(previous))
        end
      end

      def answer
        submit_change do |session, id, body|
          decision, duplicates = appointment_answer!(body, ANSWERS.keys)
          version = Change.respond!(session, id, version: body["version"], decision: decision, confirmed_duplicates: duplicates)
          verify_appointment_duplicates!(id, duplicates)
          change_result!(id, version, ANSWERS.fetch(body["decision"]))
        end
      end

      private

      def submit_change(&block)
        submit_appointment(invalid: "invalid_change", unavailable: "change_unavailable", &block)
      end

      def requested_start!(value)
        raise InvalidAppointmentInput unless value.is_a?(String) && /\A\d{4}-\d\d-\d\dT\d\d:\d\d:00\.000Z\z/.match?(value)
        time = Time.iso8601(value)
        raise InvalidAppointmentInput unless time.utc.iso8601(3) == value
        time.in_time_zone
      rescue ArgumentError
        raise InvalidAppointmentInput
      end

      def change_result!(id, version, expected)
        state = Order.where(id: id).pick(Arel.sql("details#>>'{change,state}'"))
        raise InvalidAppointmentResult unless expected.include?(state)
        { version: version, state: state }
      end
    end
  end
end
