module Api
  module MiniProgram
    class AppointmentFeedbackStatusesController < BaseController
      wrap_parameters false

      Inconsistent = ::Appointments::FeedbackSubmission::Inconsistent

      # This reports the submission step only. There is currently no trusted
      # patient grant for the contents, even for a self-labelled profile.
      def show
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "服务反馈进度查询参数无效")
        end
        number = request.path_parameters[:number]
        return head :not_found unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)

        result = buyer_session.transaction do |buyer|
          orders = Order.appointments.where(user_id: buyer.id, order_no: number, status: %w[pending_completion completed])
          raise Patients::Denied unless buyer.id == @user.id && orders.exists?

          Patient.active.select(:id).scoping do
            ::Appointments::PaymentReceiver.locked(orders) { |order| submission(order) }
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

      def submission(order)
        raise Inconsistent unless order.lock_version.between?(0, AccountPagination::MAX_SAFE_INTEGER)
        fact = ::Appointments::FeedbackSubmission.check!(order)
        { number: order.order_no, version: order.lock_version, required: fact.required,
          status: fact.submitted ? "submitted" : "skipped", access: fact.submitted ? "unverified" : "not_applicable" }
      end
    end
  end
end
