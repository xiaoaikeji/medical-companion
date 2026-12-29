module Api
  module MiniProgram
    class AppointmentCoversController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      def create
        submit_appointment(invalid: "invalid_appointment_payment", unavailable: "appointment_payment_unavailable") do |session, id, body|
          appointment_fields!(body)
          session.transaction do |buyer, identity|
            raise Patients::Denied unless buyer.id == @user.id && identity.id == @identity.id
            ::Appointments::PaymentReceiver.locked(Order.appointments.where(id: id, user_id: buyer.id)) do |order|
              raise Patients::Denied unless order.app_id == @app.id
              raise InvalidAppointmentResult unless order.lock_version == body.fetch("version")
              ticket = AppointmentCoverTicket.new(order, identity).take!
              result = ::Appointments::Payment.new(session).cover!(id, ticket: ticket)
              receipt!(order.reload, result, body.fetch("version"))
            end
          end
        end
      rescue ::Appointments::Intake::Invalid, Marketing::Error, Points::Error, Memberships::Error,
          ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        render_error(:conflict, "appointment_payment_unavailable", "暂时无法办理，请刷新原预约后核对")
      end

      private

      def receipt!(order, result, version)
        raise InvalidAppointmentResult unless result.is_a?(Order) && result == order && result.lock_version == order.lock_version &&
          appointment_integer?(order.lock_version, version + 1) && !order.details.key?(AppointmentCoverTicket::FIELD) &&
          order.status == "pending_confirmation" && order.payment_label_key == "covered" && order.amount_due == 0 &&
          order.reported_paid == 0 && !order.payment_no && !order.paid_at && !order.expires_at &&
          order.payment.keys == [ "covered_at" ] && Time.iso8601(order.payment.fetch("covered_at")) <= Time.current
        { version: order.lock_version, segment_number: nil, status: order.status, payment_status: order.payment_label_key,
          amount_due: order.amount_due, paid: order.reported_paid, paid_at: nil, expires_at: nil, review: false, extension_review: false }
      end
    end
  end
end
