module Api
  module MiniProgram
    class StaffScheduleEditsController < BaseController
      wrap_parameters false
      Edit = MiniProgramRole::ScheduleEdit
      class Malformed < StandardError; end

      def show
        perform do |edit|
          query = request.query_parameters
          raise Malformed unless request.raw_post.to_s.empty? && request.request_parameters.empty? &&
            !request.query_string.include?("&") && query.keys == [ "day" ] && day?(query["day"])
          edit.read(query["day"])
        end
      end

      def preview
        perform { |edit| edit.preview(input) }
      end

      def confirm
        perform { |edit| edit.confirm!(input(confirm: true)) }
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /\A(?:slots|version|confirmation)\z/i ])
        super
      end

      def perform
        session = MiniProgramRole::StaffSession.new(app: @app, token: session_token, role_version: role_version)
        render json: yield(Edit.new(session, role_version: role_version))
      rescue Malformed, JSON::ParserError
        render_error(:bad_request, "invalid_schedule_input", "请核对日期和排班内容")
      rescue Edit::Invalid, TakerSchedule::Invalid
        render_error(:unprocessable_content, "invalid_schedule", "请确认本次调整，核对时段和项目范围")
      rescue Patients::Denied, ActiveRecord::RecordNotFound
        with_current_user { head :not_found }
      rescue Edit::Changed, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked, ActiveRecord::StaleObjectError,
          ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved, ActiveRecord::RecordNotUnique, Catalog::Error, KeyError, ArgumentError, TypeError
        render_error(:conflict, "schedule_changed", "排班或受影响的预约已变化，请重新读取并预览")
      end

      def input(confirm: false)
        raise Malformed unless request.query_string.empty? && request.media_type == "application/json"
        data = JSON.parse(request.raw_post, allow_duplicate_key: false)
        keys = %w[day mode slots version]
        keys.unshift("confirmation") if confirm
        raise Malformed unless data.is_a?(Hash) && data.keys.sort == keys && day?(data["day"]) &&
          data["slots"].is_a?(Array) && token?(data["version"]) && (!confirm || token?(data["confirmation"]))
        data
      end

      def token?(value) = value.is_a?(String) && MiniProgramRole::VERSION.match?(value)
      def day?(value) = value.is_a?(String) && (value.match?(/\A[1-7]\z/) || TakerSchedule.date(value))
    end
  end
end
