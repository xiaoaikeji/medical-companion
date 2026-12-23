class TakerScheduleChange < TakerChange
  def token(key)
    ticket(:schedule, key, revision)
  end

  def apply!(key:, token:, mode:, rows:)
    apply_batch!(key: key, token: token, changes: { key => { "mode" => mode, "slots" => rows } })
  end

  def apply_batch!(key:, token:, changes:)
    period = TakerSchedule.period(key)
    authorized_transaction do |admin|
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

      @record.update!(profile: @record.profile.merge("schedule" => data))
      events.each do |details|
        Log.record!(actor: admin, category: "personnel", action: "taker.schedule", target: @record, details: details)
      end
      true
    end
  end

  private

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
