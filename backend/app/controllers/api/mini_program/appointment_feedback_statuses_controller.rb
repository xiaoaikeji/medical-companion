module Api
  module MiniProgram
    class AppointmentFeedbackStatusesController < BaseController
      wrap_parameters false

      Inconsistent = ::Appointments::FeedbackSubmission::Inconsistent

      # Legacy clients ask about medical access. A buyer service report is
      # a separate purpose, advertised only to clients asking for it.
      def show
        report = request.query_string == "scope=service_report"
        if (!report && request.query_string.present?) || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "服务反馈进度查询参数无效")
        end
        number = request.path_parameters[:number]
        return head :not_found unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)

        result = buyer_session.transaction do |buyer|
          orders = Order.appointments.where(user_id: buyer.id, order_no: number, status: %w[pending_completion completed])
          raise Patients::Denied unless buyer.id == @user.id && orders.exists?

          Patient.active.select(:id).scoping do
            ::Appointments::PaymentReceiver.locked(orders) { |order| submission(order, report) }
          end
        end
        render json: result
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue Inconsistent, Catalog::Error, Payments::DeliveryError, TypeError, KeyError, ArgumentError,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
        render_error(:conflict, "feedback_mismatch", "服务反馈进度待核实，请刷新原单")
      end

      private

      def submission(order, report)
        raise Inconsistent unless order.lock_version.between?(0, AccountPagination::MAX_SAFE_INTEGER)
        fact = ::Appointments::FeedbackSubmission.check!(order)
        access = if !fact.submitted
          "not_applicable"
        elsif report && ::Appointments::ServiceReport.current?(order)
          "service_report"
        else
          "unverified"
        end
        { number: order.order_no, version: order.lock_version, required: fact.required,
          status: fact.submitted ? "submitted" : "skipped", access: access }
      end
    end
  end
end
