class TakerScheduleChange < TakerChange
  class Review < StandardError
    attr_reader :events, :bookings, :proof, :replaced

    def initialize(events, bookings, proof, replaced:)
      @events, @bookings, @proof, @replaced = events, bookings, proof, replaced
      super("请核对调班影响")
    end
  end

  def token(key)
    ticket(:schedule, key, revision)
  end

  def apply!(key:, token:, mode:, rows:)
    apply_batch!(key: key, token: token, changes: { key => { "mode" => mode, "slots" => rows } })
  end

  def apply_batch!(key:, token:, changes:, confirmation: nil)
    period = TakerSchedule.period(key)
    authorized_transaction do |admin, access|
      Category.synchronize!(shared: true)
      unless @record.status.in?([ 1, 4 ]) && valid_ticket?(token, :schedule, key, revision)
        raise Conflict, "排班或档案已变化，请刷新后核对"
      end
      data = @record.schedule.deep_dup
      days = data[period] ||= {}
      events = changes.filter_map do |day, edit|
        raise TakerSchedule::Invalid, "每周排班和日期调班请分别保存" unless TakerSchedule.period(day) == period

        before = days[day]
        case edit["mode"]
        when "restore"
          raise Conflict, STALE unless period == "dates" && days.key?(day)
          days.delete(day)
        when "rest"
          days[day] = []
        when "work"
          days[day] = validated_slots(day, edit.fetch("slots"))
        else
          raise TakerSchedule::Invalid, "请选择接单时段或全天休息"
        end
        { day: day, before: before, after: days[day] } unless before == days[day]
      end
      next false if events.empty?

      bookings = TakerScheduleImpact.new(@record, data, events).bookings(access)
      verify_impact!(confirmation, token, events, bookings)
      @record.update!(profile: @record.profile.merge("schedule" => data))
      events.each do |details|
        affected = bookings.select { |item| item.days.include?(details[:day]) }
        details[:affected] = affected.map(&:audit) if affected.any?
        Log.record!(actor: admin, category: "personnel", action: "taker.schedule", target: @record, details: details)
      end
      true
    end
  end

  private

  def verify_impact!(confirmation, token, events, bookings)
    if bookings.empty?
      return if confirmation.blank?

      raise TakerSchedule::Invalid, "预约情况已变化，当前没有受影响的预约。请重新核对后保存。"
    end

    # Only the digest goes to the browser. Bind the entire batch, including
    # days without bookings, and the original signed schedule revision.
    basis = [ token, events.sort_by { |event| event[:day] }, bookings.map { |item| [ item.audit, item.days ] } ]
    digest = Digest::SHA256.hexdigest(basis.to_json)
    return if valid_ticket?(confirmation, :schedule_impact, digest)

    raise Review.new(events, bookings, ticket(:schedule_impact, digest), replaced: confirmation.present?)
  end

  def validated_slots(day, rows)
    slots = TakerSchedule.normalize(rows)
    check_services!(slots.flat_map { |slot| slot.fetch("service_ids", []) }.uniq)
    slots
  rescue TakerSchedule::Invalid => e
    raise TakerSchedule::Invalid, "#{TakerSchedule.label(day)} · #{e.message}"
  end

  def revision
    last = Log.where(category: "personnel", action: "taker.schedule", target_type: "Taker", target_id: @record.id).maximum(:id)
    Digest::SHA256.hexdigest([ @record.schedule, last ].to_json)
  end

  def check_services!(ids)
    return if ids.empty?

    rows = Service.supplying.where(id: ids).to_a
    raise TakerSchedule::Invalid, "项目已暂停或归档，请重新选择" unless rows.size == ids.size

    rows.each { |service| service.bookable!(redemption: true) }
  rescue Catalog::Error => e
    raise TakerSchedule::Invalid, e.message
  end
end
