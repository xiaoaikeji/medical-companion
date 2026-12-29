module Api
  module MiniProgram
    class PeopleController < BaseController
      wrap_parameters false

      class InvalidQuery < StandardError; end
      class Unavailable < StandardError; end

      def availability
        parse_query!
        owner = @user.id
        result = ApplicationRecord.uncached do
          with_current_user do
            raise MiniProgramSession::Expired unless owner == @user.id
            public_times
          end
        end
        render json: result
      rescue InvalidQuery
        render_error(:bad_request, "invalid_query", "请核对项目、地区和查询日期")
      rescue ActiveRecord::RecordNotFound
        head :not_found
      rescue Unavailable, Catalog::Error, TakerSchedule::Invalid, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
        render_error(:conflict, "availability_unavailable", "暂时无法核实可约时间，请重新选择")
      end

      private

      def parse_query!
        query = request.query_parameters
        keys = %w[service_id area_id date hospital_id selected_skill_ids]
        unless request.raw_post.to_s.empty? && request.request_parameters.empty? && (query.keys - keys).empty? &&
            request.query_string.split("&", -1).size == query.size && query.values.all? { |v| v.is_a?(String) && v.present? }
          raise InvalidQuery
        end
        @person_id = identifier!(params[:id])
        @service_id = identifier!(query["service_id"])
        @area_id = identifier!(query["area_id"])
        @hospital_id = identifier!(query["hospital_id"]) if query.key?("hospital_id")
        @day = TakerSchedule.date(query["date"])
        @selected = query.fetch("selected_skill_ids", "").split(",", -1).map { |id| identifier!(id) }
        raise InvalidQuery unless @day && @selected.uniq == @selected
      end

      def identifier!(value)
        id = Directory.id(value)
        raise InvalidQuery unless id && id <= AccountPagination::MAX_SAFE_INTEGER
        id
      end

      # Buyer advisory only. Recheck eligibility for every read; the actual
      # appointment, including patient conflicts, is checked during intake.
      def public_times
        Category.synchronize!(shared: true)
        service = Service.for_sale.lock("FOR SHARE NOWAIT").find(@service_id)
        raise InvalidQuery unless @hospital_id.present? == (service.location_type == "hospital")
        settings = Setting.lock("FOR SHARE NOWAIT").find_by(key: "booking")&.settings
        raise Unavailable unless settings
        place = location!(settings)
        groups = service.requirements
        raise ActiveRecord::RecordNotFound unless (@selected - groups.flatten).empty?
        Skill.where(id: groups.flatten).order(:id).lock("FOR SHARE NOWAIT").load
        catalog = Directory::ServiceCatalog.new(place, cover_url: nil)
        raise ActiveRecord::RecordNotFound unless catalog.available?(service.id)

        person = Taker.covering(place).where(status: 1).where.not(user_id: @user.id).lock("FOR SHARE NOWAIT").find(@person_id)
        # Buyers may also be workers, so never wait on a second account.
        account = User.lock("FOR SHARE NOWAIT").find_by!(id: person.user_id, status: "active")
        validate_preferences!(person)
        now = Time.current
        eligibility = TakerEligibility.new(person, items: person.taker_skills.preload(:skill, :proofs_attachments), account: account, at: now)
        unless eligibility.identity_issues(buyer_id: @user.id).empty? &&
            eligibility.restrictions(service, groups: groups, selected: @selected).empty?
          raise ActiveRecord::RecordNotFound
        end
        raise Unavailable unless person.nickname.present? && person.nickname.size <= 100
        validate_schedule!(person.schedule)
        result = TakerAvailability.for_day(taker: person, service: service, date: @day, now: now, buyer_id: @user.id,
          area_id: @area_id, hospital_id: @hospital_id, selected_skill_ids: @selected)
        { id: person.id, nickname: person.nickname, service_id: service.id, area_id: @area_id, hospital_id: @hospital_id,
          date: @day.iso8601, selected_skill_ids: @selected, duration_minutes: result.duration,
          ranges: result.ranges.map { |first, last| { first: clock(first), last: clock(last) } } }
      end

      def location!(settings)
        if @hospital_id
          raise ActiveRecord::RecordNotFound unless settings["hospital_enabled"] == true
          campus = Hospital.selectable.lock("FOR SHARE NOWAIT").find(@hospital_id)
        end
        area = Area.find(campus ? campus.area_id : @area_id)
        ids = area.lineage.map(&:id)
        chain = Area.where(id: ids).order(:id).lock("FOR SHARE NOWAIT").index_by(&:id)
        raise ActiveRecord::RecordNotFound unless chain[@area_id]&.covered_by
        area
      end

      def clock(minute) = format("%02d:%02d", minute / 60, minute % 60)

      def validate_preferences!(person)
        preferences = person.profile.fetch("preferences", {})
        raise Unavailable unless preferences.is_a?(Hash)
        [ person.audit.fetch("approved_service_ids", []), person.audit.fetch("blocked_service_ids", []),
          preferences.fetch("excluded_service_ids", []) ].each do |ids|
          raise Unavailable unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && Directory.id(id) }
        end
      end

      # A malformed legacy shift must not silently become a public opening.
      # Check the stored shape before reusing the canonical time calculator.
      def validate_schedule!(data)
        raise Unavailable unless data.is_a?(Hash) && (data.keys - %w[dates weekly leaves]).empty?
        %w[dates weekly].each do |period|
          days = data.fetch(period, {})
          raise Unavailable unless days.is_a?(Hash)
          days.each do |key, slots|
            raise Unavailable unless TakerSchedule.period(key) == period && slots.is_a?(Array)
            next if slots.empty?

            rows = slots.map do |slot|
              raise Unavailable unless slot.is_a?(Hash) && slot["start"].is_a?(String) && slot["end"].is_a?(String)
              if slot.key?("service_ids")
                ids = slot["service_ids"]
                raise Unavailable unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && Directory.id(id) }
              end
              slot.merge("scope" => slot.key?("service_ids") ? "only" : "all")
            end
            raise Unavailable unless TakerSchedule.normalize(rows) == slots
          end
        end
        leaves = data.fetch("leaves", [])
        raise Unavailable unless leaves.is_a?(Array) && leaves.all? do |leave|
          leave.is_a?(Hash) && Appointments::Leave::STATES.key?(leave["status"]) &&
            (!leave["status"].in?(%w[pending approved]) || %w[start_at end_at].all? { |key| leave[key].is_a?(String) })
        end
      end
    end
  end
end
