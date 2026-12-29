module Api
  module MiniProgram
    class AppointmentFeedbackController < BaseController
      wrap_parameters false

      MAX_SAFE_INTEGER = 9_007_199_254_740_991
      ISO_TIME_WITH_ZONE = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\z/
      REVIEW_STATUSES = %w[待检测 已公开 检测异常 已隐藏].freeze
      UPDATE_STEPS = (::Appointments::ComplaintCase::STEPS.keys + [ "withdrawn" ]).freeze

      class InvalidFeedback < StandardError; end

      def review
        read_feedback do |session, id, number|
          serialize_review(number, ::Appointments::Reviews.mine(session, id, direction: 1))
        end
      end

      def complaints
        read_feedback do |session, id, number|
          items = ::Appointments::Complaint.history(session, id)
          { number: number, items: serialize_complaints(number, items) }
        end
      end

      private

      def read_feedback
        if request.query_parameters.any? || !request.raw_post.to_s.empty? || request.request_parameters.any?
          return render_error(:bad_request, "invalid_query", "预约反馈查询参数无效")
        end

        number = request.path_parameters[:number]
        return head :not_found unless number.is_a?(String) && BusinessNumber::FORMAT.match?(number)

        # Both services recheck the buyer and original order in their own session transaction.
        id = Order.appointments.where(user_id: @user.id, order_no: number).pick(:id)
        return head :not_found unless id

        session = Patients::Session.new(app: @app, token: session_token)
        render json: yield(session, id, number)
      rescue Patients::Denied
        with_current_user { head :not_found }
      rescue InvalidFeedback
        render_error(:conflict, "appointment_mismatch", "预约反馈信息异常，请稍后重试")
      end

      def serialize_review(number, data)
        raise InvalidFeedback unless data.is_a?(Hash)

        version = data[:version]
        due_at = parse_time(data[:due_at])
        raise InvalidFeedback unless valid_non_negative?(version)

        unless data.key?(:id)
          raise InvalidFeedback unless version.zero?

          return { number: number, version: 0, due_at: due_at, review: nil }
        end

        raise InvalidFeedback if data[:id].nil? || version.zero?

        rating = data[:rating]
        content = data[:content]
        status = data[:status]
        edits = data[:edits]
        photos = data[:photos]
        issues = data[:issues]
        message = data[:message]

        raise InvalidFeedback unless rating.is_a?(Integer) && (1..5).cover?(rating)
        raise InvalidFeedback unless content.nil? || content.is_a?(String)
        raise InvalidFeedback unless status.is_a?(String) && REVIEW_STATUSES.include?(status)
        raise InvalidFeedback unless edits.is_a?(Integer) && (edits == 0 || edits == 1)
        raise InvalidFeedback unless photos.is_a?(Array) && valid_non_negative?(photos.size)
        raise InvalidFeedback unless issues.is_a?(Array) && issues.all? { |item| item.is_a?(String) && !item.strip.empty? }
        raise InvalidFeedback unless message.nil? || message.is_a?(String)

        {
          number: number,
          version: version,
          due_at: due_at,
          review: {
            rating: rating,
            content: content,
            status: status,
            edits: edits,
            edit_until: parse_time(data[:edit_until], allow_nil: true),
            photo_count: photos.size,
            issues: issues.dup,
            message: message
          }
        }
      end

      def serialize_complaints(number, items)
        raise InvalidFeedback unless items.is_a?(Array)

        items.map do |item|
          raise InvalidFeedback unless item.is_a?(Hash)
          raise InvalidFeedback unless item["order_no"] == number

          no = item["no"]
          type = item["type"]
          version = item["version"]
          order_version = item["order_version"]
          status = item["status"]
          description = item["description"]

          raise InvalidFeedback unless no.is_a?(String) && BusinessNumber::FORMAT.match?(no)
          raise InvalidFeedback unless type.is_a?(String) && ::Appointments::ComplaintCase::TYPES.include?(type)
          raise InvalidFeedback unless valid_non_negative?(version)
          raise InvalidFeedback unless valid_non_negative?(order_version)
          raise InvalidFeedback unless status.is_a?(String) && ::Appointments::ComplaintCase::STATES.key?(status)
          raise InvalidFeedback unless description.is_a?(String) && !description.strip.empty?

          {
            no: no,
            type: type,
            version: version,
            order_version: order_version,
            status: status,
            description: description,
            submitted_at: parse_time(item["submitted_at"]),
            respond_by: parse_time(item["respond_by"]),
            resolve_by: parse_time(item["resolve_by"]),
            withdrawn_at: parse_time(item["withdrawn_at"], allow_nil: true),
            closed_at: parse_time(item["closed_at"], allow_nil: true),
            updates: serialize_updates(item["updates"])
          }
        end
      end

      def serialize_updates(updates)
        raise InvalidFeedback unless updates.is_a?(Array)

        updates.map do |entry|
          raise InvalidFeedback unless entry.is_a?(Hash)

          step = entry["step"]
          reply = entry["reply"]
          next_step = entry["next_step"]

          raise InvalidFeedback unless step.is_a?(String) && UPDATE_STEPS.include?(step)
          raise InvalidFeedback unless reply.nil? || reply.is_a?(String)
          raise InvalidFeedback unless next_step.nil? || next_step.is_a?(String)

          {
            step: step,
            at: parse_time(entry["at"]),
            reply: reply,
            next_step: next_step
          }
        end
      end

      def valid_non_negative?(value)
        value.is_a?(Integer) && value.between?(0, MAX_SAFE_INTEGER)
      end

      def parse_time(value, allow_nil: false)
        return nil if allow_nil && value.nil?
        raise InvalidFeedback unless value.is_a?(String) && ISO_TIME_WITH_ZONE.match?(value)

        Time.iso8601(value).utc.iso8601(3)
      rescue ArgumentError
        raise InvalidFeedback
      end
    end
  end
end
