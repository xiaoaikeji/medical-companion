class MiniProgramRole
  # The personnel account edits one weekday or calendar date. Never borrow
  # an administrator grant or treat the preview as a change to an order.
  class ScheduleEdit
    class Invalid < StandardError; end
    class Changed < StandardError; end
    Scope = Data.define(:orders)
    MAX = 9_007_199_254_740_991
    ACTION = "taker.schedule"

    def initialize(session, role_version:)
      raise Patients::Denied unless session.is_a?(StaffSession)
      @session, @role_version = session, role_version
    end

    def read(day)
      with_person(day) do
        current(@schedule).merge(day: day, version: revision, services: @services.map { |row| { id: row.id, name: row.name } })
      end
    end

    def preview(input)
      with_person(input.fetch("day")) { proposal(input) }
    end

    def confirm!(input)
      with_person(input.fetch("day")) do
        review = proposal(input)
        raise Changed unless ActiveSupport::SecurityUtils.secure_compare(review[:confirmation], input.fetch("confirmation"))

        @person.update!(profile: @person.profile.merge("schedule" => @proposed))
        event = @event.dup
        event[:affected] = @affected.map(&:audit) if @affected.any?
        Log.record!(source: "user", category: "personnel", action: ACTION, actor: @user, target: @person, details: event)
        @schedule = @person.reload.schedule
        saved = revision
        raise Changed unless @schedule == @proposed && saved != review[:version]

        review.merge(previous_version: review[:version], version: saved)
      end
    end

    private

    def with_person(day)
      @day = day
      @period = TakerSchedule.period(day)
      @date = TakerSchedule.date(day)
      @session.transaction do |user, proof|
        @user = user
        @person = Taker.live.where(user_id: user.id, status: [ 1, 4 ]).lock("FOR UPDATE NOWAIT").take!
        raise Patients::Denied unless MiniProgramRole.current_worker?(proof, @person)
        raise Changed unless @person.profile.is_a?(Hash)
        @schedule = @person.schedule
        validate_schedule!
        Category.synchronize!(shared: true)
        @services = Service.supplying.order(:sort, :id).select do |service|
          service.bookable!(redemption: true)
        rescue Catalog::Error
          false
        end
        raise Changed unless @services.all? { |service| valid_id?(service.id) && service.name.present? }
        yield
      end
    end

    def digest(values)
      key = Rails.application.key_generator.generate_key("staff schedule edit v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, values.to_json)
    end

    def revision
      last = Log.where(category: "personnel", action: ACTION, target_type: "Taker", target_id: @person.id).maximum(:id)
      digest([ @role_version, @person.id, @user.id, @person.staff_epoch, @person.status, @person.updated_at.iso8601(6),
        @day, @schedule, last, @services.map { |service| [ service.id, service.lock_version, service.name ] } ])
    end

    def valid_id?(id) = id.is_a?(Integer) && id.between?(1, MAX)

    def validate_schedule!
      raise Changed unless @schedule.is_a?(Hash) && (@schedule.keys - %w[weekly dates leaves]).empty?
      leaves = @schedule.fetch("leaves", [])
      raise Changed unless leaves.is_a?(Array) && leaves.all? { |row| row.is_a?(Hash) }
      %w[weekly dates].each do |period|
        days = @schedule.fetch(period, {})
        raise Changed unless days.is_a?(Hash)
        days.each do |day, slots|
          raise Changed unless TakerSchedule.period(day) == period && slots.is_a?(Array)
          next if slots.empty?
          raise Changed unless slots.all? { |slot| slot.is_a?(Hash) && (!slot.key?("service_ids") || slot["service_ids"]) }
          rows = slots.map { |slot| { "service_ids" => nil }.merge(slot) }
          raise Changed unless normalize(rows) == slots
        end
      end
    rescue Invalid, TakerSchedule::Invalid
      raise Changed
    end

    def normalize(rows)
      raise Invalid unless rows.is_a?(Array) && rows.any?
      slots = rows.map do |slot|
        raise Invalid unless slot.is_a?(Hash) && slot.keys.sort == %w[end service_ids start] &&
          slot["start"].is_a?(String) && slot["end"].is_a?(String)
        ids = slot["service_ids"]
        raise Invalid unless ids.nil? || (ids.is_a?(Array) && ids.any? && ids.uniq == ids && ids.all? { |id| valid_id?(id) })
        slot.merge("scope" => ids ? "only" : "all")
      end
      TakerSchedule.normalize(slots)
    end

    def current(data)
      if @date
        slots = TakerSchedule.new(data).on(@date)
        exception = data.fetch("dates", {}).key?(@day)
      else
        slots = data.dig("weekly", @day)
      end
      source = slots ? (exception ? "date" : "weekly") : "none"
      state = slots ? (slots.empty? ? "rest" : "scheduled") : "unset"
      { source: source, state: state, slots: Array(slots).map { |slot| { "service_ids" => nil }.merge(slot) } }
    end

    def proposal(input)
      version = revision
      raise Changed unless ActiveSupport::SecurityUtils.secure_compare(version, input.fetch("version"))
      @proposed = @schedule.deep_dup
      days = @proposed[@period] ||= {}
      before = days[@day]
      rows = input.fetch("slots")
      mode = input.fetch("mode")
      case mode
      when "work"
        slots = normalize(rows)
        requested = slots.flat_map { |slot| slot.fetch("service_ids", []) }
        raise Invalid if (requested - @services.map(&:id)).any?
        days[@day] = slots
      when "rest"
        raise Invalid unless rows == []
        days[@day] = []
      when "restore"
        raise Invalid unless rows == [] && @date && days.key?(@day)
        days.delete(@day)
      else
        raise Invalid
      end
      raise Invalid if days[@day] == before

      @event = { day: @day, before: before, after: days[@day] }
      impacts = verify_bookings!
      token = digest([ version, mode, @event, impacts, @affected.map(&:audit) ])
      affected = @affected.map do |item|
        { kind: item.state.to_s, from: item.from.utc.iso8601(3), to: item.to.utc.iso8601(3) }
      end
      current(@proposed).merge(day: @day, mode: mode, version: version, confirmation: token,
        affected: affected, contact_required: affected.any?)
    end

    # The original calendar is shared across applications. Match a hold to
    # this person even before assignment. Never expose buyer or order IDs.
    def orders
      Order.where.not(user_id: @user.id).where(<<~SQL.squish, @person.id, @person.id.to_s)
        taker_id = ? OR (
          details #>> '{assignment,hold,status}' = 'held' AND
          COALESCE(details #>> '{assignment,coordination,taker_id}', details #>> '{assignment,requested_taker_id}') = ?
        )
      SQL
    end

    def verify_bookings!
      @affected = TakerScheduleImpact.new(@person, @proposed, [ @event ]).bookings(Scope.new(orders))
      return [] if @affected.empty?

      # The impact reader already holds each original FOR SHARE NOWAIT.
      # Bind its round and the supplement revisions even if public times
      # and states happen to be identical after another edit.
      ids = @affected.map(&:id)
      rounds = orders.appointments.where(id: ids).pluck(:id,
        Arel.sql("details #>> '{assignment,attempt_no}'"), Arel.sql("details #>> '{assignment,taker_user_id}'"))
        .index_by(&:first)
      extras = Order.for_parents(ids).order(:id).lock("FOR SHARE NOWAIT")
        .pluck(:id, :lock_version, :status, :payment_status, Arel.sql("details->>'parent_order_id'"))
      evidence = @affected.map do |item|
        id, attempt, actor = rounds.fetch(item.id)
        raise Changed unless Appointments::Leave::KINDS.key?(item.state.to_s) && item.to > item.from
        unless item.state.in?(%i[held payment_unknown])
          raise Changed unless actor == @user.id.to_s && attempt && BusinessNumber::FORMAT.match?(attempt)
        end
        [ id, attempt, actor ]
      end
      [ evidence, extras ]
    rescue TakerChange::Denied, TakerChange::Conflict, TakerSchedule::Invalid
      raise Changed
    end
  end
end
