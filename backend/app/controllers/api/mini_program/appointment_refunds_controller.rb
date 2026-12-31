module Api
  module MiniProgram
    class AppointmentRefundsController < BaseController
      wrap_parameters false

      class InvalidRefund < StandardError; end

      def index
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "退款进度查询参数无效")
        end

        number, segment = request.path_parameters.values_at(:number, :segment_number)
        return head :not_found unless business_number?(number) && (segment.nil? || business_number?(segment))

        records = Order.uncached { Order.transaction { history(number, segment) } }
        render json: { number: number, segment_number: segment, **records }
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidRefund, Catalog::Error, Payments::DeliveryError
        render_error(:conflict, "refund_mismatch", "退款记录待核实，请稍后重试")
      end

      private

      def business_number?(value)
        value.is_a?(String) && BusinessNumber::FORMAT.match?(value)
      end

      # Only resolve identifiers here. The history services lock the relevant
      # bindings in order, authenticate again, then lock the buyer and order.
      def history(number, segment)
        originals = Order.appointments.where(user_id: @user.id, order_no: number)
        parent_id = originals.pick(:id) || raise(Patients::Denied)
        session = buyer_session
        if segment
          scope = Order.for_parents(parent_id).where(user_id: @user.id, order_no: segment)
          id = scope.pick(:id) || raise(Patients::Denied)
          entries = ::Appointments::OvertimeRefund.history(session, parent_id, segment: id)
          parent = originals.select(:app_id, :patient_id, :service_id, :area_id, :hospital_id).find(parent_id)
          scope = scope.where(parent.attributes.except("id"))
            .where("jsonb_typeof(details->'parent_order_id') = 'number'")
            .where("checkout->>'choice' = 'overtime' AND jsonb_typeof(checkout->'parent_id') = 'number' AND checkout->>'parent_id' = ?", parent_id.to_s)
        else
          id = parent_id
          scope = originals
          entries = ::Appointments::ServiceRefund.history(session, id)
        end

        # Keep the history and reconciliation flags in the same locked read.
        # No channel call, notification replay or cross-order payment search.
        order = scope.select(:id, :payment_no, :payment_status, :refund, :paid, :refunded,
          "jsonb_build_object('transaction_no', payment->'transaction_no', 'issue', payment->'issue') AS payment").find(id)
        result = { items: project(order, entries) }
        result[:cancellation] = cancellation_progress(order) unless segment
        result
      end

      def project(order, entries)
        records = order.refund_items
        raise InvalidRefund unless records.all?(Hash)
        by_number = records.index_by { |item| item["refund_no"] }
        raise InvalidRefund unless by_number.size == records.size

        entries.map do |entry|
          number, amount, time = entry.values_at("refund_no", "requested_cents", "requested_at")
          item = by_number.fetch(number)
          verify_record!(order, item, number, amount)
          raise InvalidRefund unless time.is_a?(String)

          { refund_no: number, requested_at: Time.iso8601(time).utc.iso8601(3),
            requested_cents: amount, status: progress(order, item, entry.fetch("status")) }
        end
      rescue KeyError, ArgumentError, TypeError
        raise InvalidRefund
      end

      # Pre-service cancellation stays apart from service after-sale history.
      # Return only the latest application on the original order. Cash appears
      # only when the receipt supports success, never from the approved amount.
      def cancellation_progress(order)
        item = order.cancellation_request
        return unless item

        number = item["refund_no"]
        # Same requested amount as the finance records after a review.
        amount = item.fetch("requested_cents") { item.dig("suggestion", "basis", "applied_cents") || item["amount_cents"] }
        verify_record!(order, item, number, amount)
        status = progress(order, item, item.fetch("status"))

        { refund_no: number, status: status, requested_cents: amount,
          refunded_cents: (item["payer_refund_cents"] if status == "succeeded") }
      rescue KeyError, ArgumentError, TypeError
        raise InvalidRefund
      end

      def verify_record!(order, item, number, amount)
        raise Patients::Denied unless order.payment_no.present? && order.payment["transaction_no"].present? &&
          item["payment_no"] == order.payment_no && item["transaction_no"] == order.payment["transaction_no"]
        raise InvalidRefund unless number.is_a?(String) && Payments::NUMBER.match?(number)
        raise InvalidRefund unless amount.nil? || (amount.is_a?(Integer) && amount.between?(1, AccountPagination::MAX_SAFE_INTEGER))
      end

      def progress(order, item, status)
        raise InvalidRefund unless status == "requested" || status == "pending" || ::Appointments::ServiceRefundReview::RESULTS.key?(status)
        return "unknown" if status == "pending" || item["issue"] || order.payment["issue"] || order.payment_status != "paid"
        return status unless status.in?(%w[succeeded failed])

        # A stored success may still be waiting for the actual cash receipt.
        # Pending benefit adjustments on their own do not negate a refund.
        amount, cash = item.values_at("amount_cents", "payer_refund_cents")
        reference = item["channel_refund_no"]
        return "unknown" unless item["attempted"] == true && item["verified_at"].present? &&
          reference.is_a?(String) && Payments::PROVIDER_NUMBER.match?(reference) &&
          amount.is_a?(Integer) && amount.between?(1, order.paid) &&
          item.dig("approval", "actions", "amount_cents") == amount

        if status == "succeeded"
          return status if item["channel_state"] == "SUCCESS" && !item["failure_reason"] &&
            cash.is_a?(Integer) && cash.between?(0, amount) && amount <= order.refunded
        elsif item["channel_state"] == "CLOSED" && item["failure_reason"].present? && !item["refunded_at"] && cash.in?([ nil, 0 ])
          return status
        end
        "unknown"
      end
    end
  end
end
