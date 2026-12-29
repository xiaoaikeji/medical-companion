module Api
  module MiniProgram
    class AppointmentFeedbackStatusesController < BaseController
      wrap_parameters false

      class Inconsistent < StandardError; end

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
        data = order.fulfillment
        raise Inconsistent unless data.is_a?(Hash) && order.assignment.is_a?(Hash) && order.snapshot.is_a?(Hash) && order.scheduled_at &&
          order.lock_version.between?(0, AccountPagination::MAX_SAFE_INTEGER)
        raise Patients::Denied if data["termination"] || !data["completion_submitted_at"]
        ::Appointments::Completion.verify_round!(order)
        verify_submission!(order, data)

        required = data.fetch("feedback_required")
        raise Inconsistent unless [ true, false ].include?(required) && order.snapshot.fetch("feedback_required", required) == required
        submitted = recorded?(order, data)
        raise Inconsistent if required && !submitted

        { number: order.order_no, version: order.lock_version, required: required,
          status: submitted ? "submitted" : "skipped", access: submitted ? "unverified" : "not_applicable" }
      end

      def verify_submission!(order, data)
        ended = Time.iso8601(data.fetch("ended_at"))
        raise Inconsistent unless data["completion_submitted_at"] == data["ended_at"] && ended <= Time.current &&
          Time.iso8601(data.fetch("started_at")) <= ended
        if order.status == "completed"
          raise Inconsistent unless data["state"] == "completed" && data["completion_method"].in?(%w[confirmed auto_completed]) &&
            order.completed_at&.between?(ended, Time.current)
        else
          raise Inconsistent unless data["state"] == "submitted" && !data["completion_method"] && !order.completed_at
        end
        events = data.fetch("completion_events")
        raise Inconsistent unless events.is_a?(Array) && events.all?(Hash)
        submissions = events.select { |event| event["action"] == "submitted" }
        raise Inconsistent unless submissions.one? && submissions.first["actor"] == "User" &&
          submissions.first["actor_id"] == order.assignment.fetch("taker_user_id") &&
          Time.iso8601(submissions.first.fetch("at")).between?(ended, Time.current)
      end

      # Check the order's own links without downloading or decrypting either
      # kind of evidence. Never disclose the medium, count or storage keys.
      def recorded?(order, data)
        text = data["feedback"]
        ids = data.fetch("feedback_photo_ids")
        raise Inconsistent if data.key?("feedback") && !(text.is_a?(String) && text.present?)
        raise Inconsistent unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && id.positive? } &&
          order.feedback_photos_attachments.pluck(:id).sort == ids.sort
        text.present? || ids.any?
      end
    end
  end
end
