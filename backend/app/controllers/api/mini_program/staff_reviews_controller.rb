module Api
  module MiniProgram
    class StaffReviewsController < BaseController
      include AppointmentSubmission
      wrap_parameters false

      def completed = handle { |reviews| reviews.page(cursor, received: false) }
      def index = handle { |reviews| reviews.page(cursor, received: true) }
      def internal = handle { |reviews| reviews.internal(number, attempt) }
      def show = handle { |reviews| reviews.received(number, attempt) }

      def submit
        handle do |reviews|
          body = review_json!
          keys = %w[attempt_no review_version key rating]
          keys << "content" if body.key?("content")
          appointment_fields!(body, *keys)
          unless body["key"].is_a?(String) && /\A[\w-]{1,64}\z/.match?(body["key"]) &&
              body["rating"].is_a?(Integer) && body["rating"].between?(1, 5) &&
              (!body.key?("content") || body["content"].is_a?(String))
            raise InvalidAppointmentInput
          end
          reviews.submit(number, body)
        end
      end

      def appeal
        handle do |reviews|
          body = review_json!
          appointment_fields!(body, "attempt_no", "review_version", "review_id", "reason")
          unless appointment_integer?(body["review_id"], 1) && body["review_version"].positive? &&
              body["reason"].is_a?(String) && body["reason"].present?
            raise InvalidAppointmentInput
          end
          reviews.appeal(number, body)
        end
      end

      private

      def handle
        session = MiniProgramRole::StaffSession.new(app: @app, token: session_token, role_version: role_version)
        data = ::Appointments::StaffReviews.access(session, @user.id) do |reviews|
          ActiveSupport::JSON.encode(yield reviews)
        end
        raise MiniProgramRole::Unavailable unless data
        render json: data
      rescue InvalidAppointmentInput
        render_error(:bad_request, "invalid_staff_review", "请核对评价和申诉内容")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue ::Appointments::StaffReviews::Mismatch, Catalog::Error, ActiveRecord::StaleObjectError,
          ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::RecordInvalid,
          KeyError, TypeError, ArgumentError, JSON::GeneratorError
        render_error(:conflict, "staff_review_unavailable", "评价或服务记录有变化，请刷新后核对")
      end

      def number
        value = request.path_parameters[:number]
        raise Patients::Denied unless appointment_number?(value)
        value
      end

      def read_query!
        query = request.query_parameters
        unless request.raw_post.to_s.empty? && request.request_parameters.empty? &&
            request.query_string.split("&", -1).size == query.size
          raise InvalidAppointmentInput
        end
        query
      end

      def cursor
        query = read_query!
        return nil if query.empty?
        value = query["before_id"]
        id = Directory.id(value) if value.is_a?(String)
        raise InvalidAppointmentInput unless query.keys == [ "before_id" ] && appointment_integer?(id, 1)
        id
      end

      def attempt
        query = read_query!
        raise InvalidAppointmentInput unless query.keys == [ "attempt_no" ] && appointment_number?(query["attempt_no"])
        query["attempt_no"]
      end

      def review_json!
        body = appointment_json!
        raise InvalidAppointmentInput unless appointment_number?(body["attempt_no"]) && appointment_integer?(body["review_version"])
        body
      end
    end
  end
end
