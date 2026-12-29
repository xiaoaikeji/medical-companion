module Api
  module MiniProgram
    # Keep the original Pricing ticket only in the order's filtered private
    # details. Neither the public confirmation nor the order digest is a ticket.
    class AppointmentCoverTicket
      FIELD = "appointment_cover_ticket"
      Invalid = AppointmentSubmission::InvalidAppointmentResult

      def initialize(order, identity)
        @order, @identity = order, identity
        raise Patients::Denied unless order.user_id == identity.user_id && order.app_id == identity.app.id &&
          order.details.is_a?(Hash) && order.source.is_a?(Hash) && order.source["appid"] == identity.appid
        raise Invalid unless !order.supplement? && order.status == "pending_settlement" && order.payment_status == "unpaid" &&
          order.amount_due == 0 && order.paid.zero? && !order.paid_at && !order.payment_no && order.payment == {} &&
          !order.expires_at && order.refund_status == "none" && order.cancellation.blank? && order.checkout.is_a?(Hash) &&
          order.checkout["payable"] == 0
      end

      def store!(ticket)
        raise Invalid if @order.details.key?(FIELD)
        verify!(ticket)
        sealed = cipher.encrypt_and_sign(ticket, purpose: purpose)
        @order.update!(details: @order.details.merge(FIELD => sealed))
        raise Invalid unless @order.reload.details.fetch(FIELD) == sealed
      end

      # The caller already holds the buyer, patient and order locks. A failed
      # settlement rolls back the removal along with all benefit changes.
      def take!
        sealed = @order.details[FIELD]
        raise Invalid unless sealed.is_a?(String) && sealed.present?
        ticket = cipher.decrypt_and_verify(sealed, purpose: purpose)
        verify!(ticket)
        @order.update!(details: @order.details.except(FIELD))
        ticket
      rescue ActiveSupport::MessageEncryptor::InvalidMessage
        raise Invalid, cause: nil
      end

      private

      def verify!(ticket)
        raise Invalid unless ticket.is_a?(String) && ticket.present? &&
          @order.checkout.fetch("fingerprint") == ::Appointments::Checkout.fingerprint(ticket)
      end

      def purpose
        [ @order.user_id, @order.app_id, @identity.appid, @identity.id, @order.id, @order.order_no,
          @order.patient_id, @order.service_id, @order.request_digest, @order.checkout.fetch("fingerprint"),
          @order.status, @order.payment_status ].to_json
      end

      def cipher
        key = Rails.application.key_generator.generate_key("mini program appointment cover ticket v1", 32)
        ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
      end
    end
  end
end
