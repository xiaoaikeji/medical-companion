module Api
  module MiniProgram
    class AppointmentsController < BaseController
      include AccountPagination
      wrap_parameters false

      class InvalidAppointment < StandardError; end

      rescue_from InvalidAppointment do
        render_error(:conflict, "appointment_mismatch", "预约订单信息异常，请稍后重试")
      end

      def index
        status = request.path_parameters[:status]
        scope = status ? appointments.where(status: status) : appointments
        render_account_page(scope, "预约订单") do |page|
          page.map { |order| summary(order) }
        end
      end

      def show
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "预约订单查询参数无效")
        end

        number = request.path_parameters[:number]
        return head :not_found unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)

        payload = with_current_user do
          order = appointments.select(:lock_version, :paid, :refunded, :completed_at, :expires_at,
            "COALESCE(payment_no <> '', FALSE) AS payment_started")
            .find_by(user_id: @user.id, order_no: number)
          detail(order) if order
        end
        return head :not_found unless payload

        render json: payload
      end

      private

      # The receipt issue is enough for the model's reconciliation label.
      # Leave contact data, full receipts and patient snapshots in the database.
      def appointments
        Order.appointments.select(:id, :order_no, :status, :payment_status, :refund_status,
          :priced, :payable, :scheduled_at, :created_at,
          "snapshot #> '{item,name}' AS service_name",
          "jsonb_build_object('issue', payment->'issue') AS payment")
      end

      def summary(order)
        name = order.service_name
        amount = order.amount_due
        payment = order.payment_label_key
        raise InvalidAppointment unless order.id.between?(1, MAX_SAFE_INTEGER) && BusinessNumber::FORMAT.match?(order.order_no)
        raise InvalidAppointment unless name.is_a?(String) && name.present?
        raise InvalidAppointment unless Order::STATES.key?(order.status) && Order::PAYMENT_LABELS.key?(payment)
        raise InvalidAppointment unless Order::REFUNDS.key?(order.refund_status) && (amount.nil? || valid_amount?(amount))

        {
          id: order.id, number: order.order_no, service_name: name, status: order.status,
          payment_status: payment, refund_status: order.refund_status, amount_due: amount,
          scheduled_at: order.scheduled_at&.utc&.iso8601(3), created_at: order.created_at.utc.iso8601(3)
        }
      end

      def detail(order)
        paid = order.reported_paid
        refunded = order.refunded
        payment_started = order[:payment_started]
        raise InvalidAppointment unless valid_amount?(order.lock_version) && valid_amount?(refunded)
        raise InvalidAppointment unless paid.nil? || (valid_amount?(paid) && refunded <= paid)
        raise InvalidAppointment unless payment_started == true || payment_started == false

        # The stored deadline is fixed at checkout. The server time lets the
        # buyer's countdown ignore a wrong device clock.
        summary(order).merge(version: order.lock_version, paid: paid, refunded: refunded,
          payment_started: payment_started,
          completed_at: order.completed_at&.utc&.iso8601(3),
          payment_expires_at: (order.expires_at&.utc&.iso8601(3) if order.status == "pending_payment"),
          server_time: Time.current.utc.iso8601(3))
      end

      def valid_amount?(value)
        value.is_a?(Integer) && value.between?(0, MAX_SAFE_INTEGER)
      end
    end
  end
end
