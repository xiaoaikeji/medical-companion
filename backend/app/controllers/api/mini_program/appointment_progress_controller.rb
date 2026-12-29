module Api
  module MiniProgram
    class AppointmentProgressController < BaseController
      wrap_parameters false

      class InvalidProgress < StandardError; end

      def materials
        read_progress do |session, _orders, id|
          data = ::Appointments::Materials.owner_progress(session, id)
          required, missing, pending = data.values_at(:required, :missing, :pending)
          valid = case data[:progress]
          when "none" then required.empty?
          when "missing" then missing.any?
          when "waiting", "consent" then missing.empty? && pending.any?
          when "ready" then required.any? && missing.empty? && pending.empty?
          end
          raise InvalidProgress unless valid
          data.slice(:version, :progress, :required, :missing, :pending).merge(due_at: timestamp(data[:due_at]))
        end
      end

      def completion
        read_progress do |session, orders, id|
          summary = Patient.select(:id).scoping { ::Appointments::Completion.summary(session, id) }
          raise Patients::Denied unless summary[:state].in?(%w[pending_completion completed])

          # Verify the same accepted round under the locks taken by summary.
          # Never run the clock, open feedback or acknowledge a notification.
          order = orders.select(:id, :lock_version, :user_id, :patient_id, :service_id, :area_id, :hospital_id,
            :scheduled_at, :taker_id, :status, :completed_at, :details).find(id)
          raise Patients::Denied unless order.scheduled_at
          ::Appointments::Completion.verify_round!(order)
          verify_completion!(order, summary)
          result = summary.slice(:version, :state, :label, :after_sales, :paused)
          %i[ended_at due_at completed_at review_due_at].each { |key| result[key] = timestamp(summary[key]) }
          result
        end
      end

      private

      def read_progress
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "预约进度查询参数无效")
        end
        number = request.path_parameters[:number]
        return head :not_found unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)

        orders = Order.appointments.where(user_id: @user.id, order_no: number)
        id = orders.pick(:id) || raise(Patients::Denied)
        session = Patients::Session.new(app: @app, token: session_token)
        data = Order.uncached { Order.transaction { yield session, orders, id } }
        raise InvalidProgress unless data[:version].is_a?(Integer) && data[:version].between?(0, AccountPagination::MAX_SAFE_INTEGER)

        render json: { number: number }.merge(data)
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue InvalidProgress, Catalog::Error, Payments::DeliveryError, TypeError, KeyError, ArgumentError
        render_error(:conflict, "progress_mismatch", "预约进度待核实，请稍后重试")
      end

      def verify_completion!(order, summary)
        data = order.fulfillment
        ended = Time.iso8601(data.fetch("ended_at"))
        raise InvalidProgress if ended > Time.current || summary[:completed_at] != order.completed_at
        if summary[:state] == "completed"
          raise InvalidProgress unless data["state"] == "completed" && order.completed_at&.between?(ended, Time.current) &&
            !summary[:paused] && summary[:due_at].nil?
          if data["completion_method"] == "partial"
            raise InvalidProgress unless data.dig("termination", "result") == "partial"
          else
            raise InvalidProgress unless data["completion_method"].in?(%w[confirmed auto_completed]) &&
              !data["termination"] && data["completion_submitted_at"] == data["ended_at"]
          end
        else
          raise InvalidProgress unless !order.completed_at && !summary[:review_due_at] && !data["completion_method"] &&
            !data.dig("termination", "result") && summary[:paused] == summary[:due_at].nil?
        end
      end

      def timestamp(value)
        return if value.nil?
        time = value.is_a?(String) ? Time.iso8601(value) : value
        raise InvalidProgress unless time.is_a?(Time)
        time.utc.iso8601(3)
      end
    end
  end
end
