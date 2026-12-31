module Api
  module MiniProgram
    class AppointmentSupplementsController < BaseController
      include AccountPagination
      wrap_parameters false

      class NotFound < StandardError; end
      class InvalidSupplement < StandardError; end

      rescue_from NotFound do
        head :not_found
      end

      rescue_from InvalidSupplement do
        render_error(:conflict, "appointment_mismatch", "加时补款信息异常，请稍后重试")
      end

      def index
        render_account_rows("加时补款", method(:summaries)) do |before_id, limit|
          @parent = find_parent(request.path_parameters[:number])
          rows = supplements_for(@parent).order(id: :desc)
          rows = rows.where("id < ?", before_id) if before_id
          rows.limit(limit).to_a
        end
      end

      def show
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "加时补款查询参数无效")
        end

        number = request.path_parameters[:number]
        segment_number = request.path_parameters[:segment_number]
        return head :not_found unless segment_number.is_a?(String) && BusinessNumber::FORMAT.match?(segment_number)

        payload = with_current_user do
          parent = find_parent(number)
          row = supplements_for(parent)
            .select(:lock_version, :paid, :refunded, :completed_at, :payment_no)
            .find_by(order_no: segment_number)
          detail(parent, row) if row
        end
        return head :not_found unless payload

        render json: payload
      end

      private

      def find_parent(number)
        raise NotFound unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)

        parent = Order.appointments
          .select(:id, :order_no, :user_id, :app_id, :patient_id, :service_id, :area_id, :hospital_id)
          .find_by(user_id: @user.id, order_no: number)
        raise NotFound unless parent

        parent
      end

      def supplements_for(parent)
        # Match both the held time and the checkout to this original booking.
        Order.for_parents(parent.id)
          .where(user_id: parent.user_id, app_id: parent.app_id, patient_id: parent.patient_id,
            service_id: parent.service_id, area_id: parent.area_id, hospital_id: parent.hospital_id)
          .where("jsonb_typeof(details->'parent_order_id') = 'number'")
          .where("jsonb_typeof(checkout->'parent_id') = 'number' AND checkout->>'parent_id' = ?", parent.id.to_s)
          .select(:id, :order_no, :status, :payment_status, :refund_status, :priced, :payable, :scheduled_at, :created_at,
            "jsonb_build_object('extra_minutes', details->'extra_minutes', 'extension_state', details->'extension_state') AS details",
            "jsonb_build_object('issue', payment->'issue') AS payment")
      end

      def summaries(page)
        counted_ids = ::Appointments::OvertimeLedger.new(@parent, page).paid.map(&:id)
        page.map { |row| summary(@parent, row, counted_ids) }
      end

      def summary(parent, order, counted_ids)
        minutes = order.details["extra_minutes"]
        extension_state = order.details["extension_state"]
        amount = order.amount_due
        payment = order.payment_label_key
        counted = counted_ids.include?(order.id)
        extension_review = extension_state == "review"

        raise InvalidSupplement unless order.id.is_a?(Integer) && order.id.between?(1, MAX_SAFE_INTEGER)
        raise InvalidSupplement unless BusinessNumber::FORMAT.match?(order.order_no)
        raise InvalidSupplement unless minutes.is_a?(Integer) && minutes.between?(1, MAX_SAFE_INTEGER)
        raise InvalidSupplement unless extension_state.nil? || extension_review
        raise InvalidSupplement unless Order::STATES.key?(order.status) && Order::PAYMENT_LABELS.key?(payment)
        raise InvalidSupplement unless Order::REFUNDS.key?(order.refund_status) && (amount.nil? || valid_amount?(amount))

        {
          id: order.id,
          parent_number: parent.order_no,
          number: order.order_no,
          minutes: minutes,
          status: order.status,
          payment_status: payment,
          refund_status: order.refund_status,
          amount_due: amount,
          counted: counted,
          extension_review: extension_review,
          scheduled_at: order.scheduled_at&.utc&.iso8601(3),
          created_at: order.created_at.utc.iso8601(3)
        }
      end

      def detail(parent, order)
        paid = order.reported_paid
        refunded = order.refunded
        raise InvalidSupplement unless valid_amount?(order.lock_version) && valid_amount?(refunded)
        raise InvalidSupplement unless paid.nil? || (valid_amount?(paid) && refunded <= paid)

        counted_ids = ::Appointments::OvertimeLedger.new(parent, [ order ]).paid.map(&:id)
        summary(parent, order, counted_ids).merge(
          version: order.lock_version,
          paid: paid,
          refunded: refunded,
          completed_at: order.completed_at&.utc&.iso8601(3),
          # A payment number is reserved before any channel call. Expose only
          # whether one exists, never the number itself.
          payment_started: !order.payment_no.nil?
        )
      end

      def valid_amount?(value)
        value.is_a?(Integer) && value.between?(0, MAX_SAFE_INTEGER)
      end
    end
  end
end
