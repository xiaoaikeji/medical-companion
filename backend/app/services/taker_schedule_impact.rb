# Compare only coverage removed by this edit. An existing gap elsewhere in the
# same booking must neither mask a new gap nor require an unrelated confirmation.
class TakerScheduleImpact
  Booking = Data.define(:id, :number, :state, :from, :to, :days, :version) do
    def audit
      { id: id, from: from.iso8601(6), to: to.iso8601(6), version: version, kind: state }
    end
  end

  def initialize(person, proposed, events)
    @person = person
    @before = TakerSchedule.new(person.schedule)
    @after = TakerSchedule.new(proposed)
    @days = events.pluck(:day).sort
    @exceptions = person.schedule.fetch("dates", {})
  end

  # The taker is already locked by TakerChange. Never wait on an order
  # held by dispatch, cancellation or leave while they wait for this taker.
  def bookings(access)
    facts = Appointments::Calendar.for(taker_ids: [ @person.id ])
    affected = facts.filter_map do |fact|
      next unless fact[:taker_id] == @person.id && TakerCommitments::ACTIVE.include?(fact[:state])

      from = TakerCommitments.start_of(fact)
      to = TakerCommitments.finish_of(fact)
      days = @days.select { |key| lost?(key, from, to, fact.fetch(:service_id)) }
      next if days.empty?

      Booking.new(fact[:order_id], fact[:number], fact[:state], from, to, days, fact[:version])
    end
    return [] if affected.empty?

    rows = access.orders.appointments.where(id: affected.map(&:id)).select(:id, :status, :lock_version)
      .order(:id).lock("FOR SHARE NOWAIT").index_by(&:id)
    affected.select do |item|
      row = rows[item.id]
      raise TakerChange::Denied unless row
      raise TakerChange::Conflict, "预约已变化，请重新核对" if row.lock_version != item.version

      row.status != "cancelled"
    end.sort_by { |item| [ item.from, item.id ] }
  rescue ActiveRecord::LockWaitTimeout
    raise TakerSchedule::Invalid, "预约正在变更，请稍后重新核对"
  rescue Catalog::Error, KeyError, ArgumentError, Enumerable::SoleItemExpectedError
    raise TakerSchedule::Invalid, "已有预约的时间或占用信息不完整，请核实后再调班"
  end

  private

  def lost?(key, from, to, service_id)
    if (date = TakerSchedule.date(key))
      return false if date < from.to_date || date.in_time_zone >= to

      return lost_on?(date, from, to, service_id)
    end

    date = from.to_date + (key.to_i - from.to_date.cwday) % 7
    while date.in_time_zone < to
      unless @exceptions.key?(date.iso8601)
        return true if lost_on?(date, from, to, service_id)
        # Subsequent occurrences can only be subsets of a full regular day.
        break if date.in_time_zone >= from
      end
      date += 7
    end
    false
  end

  def lost_on?(day, from, to, service_id)
    midnight = day.in_time_zone
    Array(@before.on(day)).any? do |slot|
      next if slot.key?("service_ids") && !slot["service_ids"].include?(service_id)

      left = [ from, midnight + @before.seconds(slot.fetch("start")) ].max
      right = [ to, midnight + @before.seconds(slot.fetch("end")) ].min
      left < right && @after.conflict(left, right, service_id)
    end
  end
end
