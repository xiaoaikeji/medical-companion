module Api
  module MiniProgram
    class StaffController < BaseController
      wrap_parameters false

      class InvalidStaff < StandardError; end
      class Unavailable < StandardError; end

      def profile
        return invalid_query unless empty_body? && request.query_string.empty? && request.query_parameters.empty?

        read_staff(Arel.sql("CASE WHEN status IN (1, 4) THEN nickname END")) do |status, nickname|
          can_enter = status.in?([ 1, 4 ])
          if can_enter && !(nickname.is_a?(String) && nickname.present? && nickname.length <= 100)
            raise InvalidStaff
          end
          { status: status, can_enter: can_enter, nickname: can_enter ? nickname : nil }
        end
      end

      def schedule
        query = request.query_parameters
        day = TakerSchedule.date(query["date"])
        return invalid_query unless empty_body? && day && query.keys == [ "date" ] && !request.query_string.include?("&")

        # Leave applications share the JSON object but are not part of the
        # roster. Keep their reasons, history and affected orders out of Rails.
        field = Arel.sql(<<~SQL.squish)
          CASE WHEN status IN (1, 4) THEN
            CASE WHEN profile->'schedule' IS NULL THEN '{}'::jsonb
                 WHEN jsonb_typeof(profile->'schedule') = 'object'
                  AND COALESCE(jsonb_typeof(profile#>'{schedule,leaves}'), 'array') = 'array'
                 THEN (profile->'schedule') - 'leaves'
            END
          END
        SQL
        read_staff(field) do |status, data|
          raise Unavailable unless status.in?([ 1, 4 ])
          daily_schedule!(day, data)
        end
      end

      private

      def empty_body? = request.raw_post.to_s.empty? && request.request_parameters.empty?
      def invalid_query = render_error(:bad_request, "invalid_query", "请核对人员查询条件")

      # A fresh session and the unique live binding identify the caller.
      # This read neither switches identities nor grants access to orders.
      def read_staff(field)
        owner = @user.id
        result = Taker.uncached do
          with_current_user do
            raise Unavailable unless owner == @user.id
            rows = Taker.live.where(user_id: owner).limit(2).lock("FOR SHARE NOWAIT").pluck(:status, field)
            raise InvalidStaff if rows.size > 1 || (rows.any? && !Taker::STATUSES.key?(rows.first.first))
            yield(*rows.first)
          end
        end
        render json: result
      rescue Unavailable
        render_error(:forbidden, "staff_unavailable", "当前账号不能查看人员排班")
      rescue InvalidStaff, TakerSchedule::Invalid, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
        render_error(:conflict, "staff_mismatch", "人员资料或排班待核实")
      end

      def daily_schedule!(day, data)
        raise InvalidStaff unless data.is_a?(Hash) && (data.keys - %w[weekly dates]).empty?
        dates, weekly = data.fetch("dates", {}), data.fetch("weekly", {})
        raise InvalidStaff unless dates.is_a?(Hash) && dates.each_key.all? { |key| TakerSchedule.period(key) == "dates" }
        raise InvalidStaff unless weekly.is_a?(Hash) && weekly.each_key.all? { |key| TakerSchedule.period(key) == "weekly" }
        source = if dates.key?(day.iso8601)
          "date"
        elsif weekly.key?(day.cwday.to_s)
          "weekly"
        else
          return { date: day.iso8601, source: "none", state: "unset", slots: [] }
        end
        slots = TakerSchedule.new(data).on(day)
        raise InvalidStaff unless slots.is_a?(Array)
        validate_slots!(slots) unless slots.empty?
        { date: day.iso8601, source: source, state: slots.empty? ? "rest" : "scheduled",
          slots: slots.map { |slot| { start: slot["start"], end: slot["end"], service_ids: slot["service_ids"] } } }
      end

      def validate_slots!(slots)
        rows = slots.map do |slot|
          raise InvalidStaff unless slot.is_a?(Hash) && slot["start"].is_a?(String) && slot["end"].is_a?(String)
          if slot.key?("service_ids")
            ids = slot["service_ids"]
            raise InvalidStaff unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && id.between?(1, AccountPagination::MAX_SAFE_INTEGER) }
          end
          slot.merge("scope" => slot.key?("service_ids") ? "only" : "all")
        end
        # Never silently reorder or deduplicate historical data on a GET.
        raise InvalidStaff unless TakerSchedule.normalize(rows) == slots
      end
    end
  end
end
