module Api
  module MiniProgram
    class AppointmentContactsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      Change = ::Appointments::ContactChange

      def show
        unless request.query_string.empty? && request.raw_post.to_s.empty?
          return render_error(:bad_request, "invalid_query", "本单联系人查询无需参数")
        end
        number = request.path_parameters[:number]
        return head :not_found unless appointment_number?(number)

        id = Order.appointments.where(user_id: @user.id, order_no: number).pick(:id) || raise(Patients::Denied)
        data = Change.new(buyer_session).read(id)
        raise InvalidAppointmentResult unless appointment_integer?(data[:version])

        render json: data.merge(number: number)
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidAppointmentResult, Catalog::Error, Payments::Error, Marketing::Pending,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, KeyError, TypeError, ArgumentError
        render_error(:conflict, "contact_unavailable", "请刷新原预约后核对")
      end

      def create
        submit_appointment(invalid: "invalid_contact", unavailable: "contact_unavailable") do |session, id, body|
          changes = body.except("version")
          raise InvalidAppointmentInput if changes.empty? || (changes.keys - %w[contact remark]).any?
          if changes.key?("contact")
            person = changes["contact"]
            raise InvalidAppointmentInput unless person.is_a?(Hash) && person.any? && (person.keys - %w[name phone]).empty?
          end
          Change.new(session).update!(id, version: body.fetch("version"), changes: changes)
        rescue Change::Invalid
          raise InvalidAppointmentInput
        end
      end
    end
  end
end
