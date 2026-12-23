class TakerScheduleChange < TakerChange
  def token(key)
    ticket(:schedule, key, revision)
  end

  def apply!(key:, token:, mode:, rows:)
    period = TakerSchedule.period(key)
    authorized_transaction do |admin|
      Category.synchronize!(shared: true)
      unless @record.status.in?([ 1, 4 ]) && valid_ticket?(token, :schedule, key, revision)
        raise Conflict, "排班或档案已变化，请刷新后核对"
      end
      data = @record.schedule.deep_dup
      days = data[period] ||= {}
      original = days[key]
      case mode
      when "restore"
        raise Conflict, STALE unless period == "dates" && days.key?(key)
        days.delete(key)
      when "rest"
        days[key] = []
      when "work"
        slots = TakerSchedule.normalize(rows)
        check_services!(slots.flat_map { |slot| slot.fetch("service_ids", []) }.uniq)
        days[key] = slots
      else
        raise TakerSchedule::Invalid, "请选择接单时段或全天休息"
      end
      next false if days[key] == original

      @record.update!(profile: @record.profile.merge("schedule" => data))
      Log.record!(actor: admin, category: "personnel", action: "taker.schedule", target: @record,
        details: { day: key, before: original, after: days[key] })
      true
    end
  end

  private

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
