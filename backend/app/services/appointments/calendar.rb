module Appointments
  # The same calendar serves both mini programs. A request or proposal alone
  # never reserves a worker. Presence is checked separately, even without staff.
  class Calendar
    def self.for(taker_ids:, patient_id: nil, except: nil)
      ids = taker_ids.map(&:to_s)
      unresolved = Order.where(status: "cancelled", payment_status: %w[unpaid paying])
        .where("details#>>'{assignment,hold,status}' = 'held'")
      rows = Order.unfinished.where.not(status: "pending_completion").or(unresolved)
      rows = rows.where.not(id: except) if except
      people = rows.where(taker_id: taker_ids).or(rows.where(<<~SQL.squish, ids))
        COALESCE(details#>>'{assignment,coordination,taker_id}',
                 details#>>'{assignment,requested_taker_id}') IN (?)
        AND details#>>'{assignment,hold,status}' = 'held'
      SQL
      people = people.or(rows.where(patient_id: patient_id)) if patient_id
      orders = people.where("details->>'kind' IS DISTINCT FROM 'overtime'").order(:id).to_a
      return [] if orders.empty?

      extras = Order.where("details->>'kind' = 'overtime' AND details->>'parent_order_id' IN (?)",
        orders.map { |row| row.id.to_s }).where.not(status: "cancelled").group_by { |row| row.details["parent_order_id"].to_s }
      orders.filter_map do |row|
        fact = new(row).fact(extras.fetch(row.id.to_s, []))
        fact if fact[:taker_id] || fact[:patient_id] == patient_id
      end
    end

    def initialize(row)
      @row = row
      @assignment = row.details.fetch("assignment", {})
    end

    def fact(extras)
      start = @row.scheduled_at
      duration = @row.item.fetch("duration")
      presence = @row.snapshot.fetch("requires_presence")
      invalid! unless duration.is_a?(Integer) && duration.positive? && [ true, false ].include?(presence)
      finish = start + duration.minutes if start
      state, person = assignment
      hold = @assignment["hold"]
      if hold && hold.fetch("status") == "held"
        invalid! unless state == :coordinating && @row.status.in?(%w[pending_payment cancelled pending_confirmation]) &&
          time(hold.fetch("start_at")) == start && time(hold.fetch("end_at")) == finish
        person = @assignment.dig("coordination", "taker_id") || @assignment["requested_taker_id"]
        state = @row.payment_status == "paying" ? :payment_unknown : :held
      elsif hold && !hold["status"].in?(%w[released converted])
        invalid!
      end
      invalid! if state != :coordinating && (!Directory.id(person) || !start)
      actual, ended = %w[started_at ended_at].map { |key| time(@row.details.dig("fulfillment", key)) }
      invalid! if ended && (!actual || ended < actual)
      if actual
        start = actual
        finish = actual + duration.minutes
      end
      { order_id: @row.id, number: @row.order_no, version: @row.lock_version, service_id: @row.service_id,
        patient_id: @row.patient_id, requires_presence: presence, state: state, taker_id: Directory.id(person),
        confirmed_hospital_id: @row.hospital_id, start_at: start, end_at: finish, actual_start_at: actual,
        actual_end_at: ended, extended_until: extension(finish, extras) }
    rescue KeyError, ArgumentError, TypeError
      invalid!
    end

    private

    def assignment
      return [ :serving, @row.taker_id ] if @row.status == "in_service"
      case @assignment["status"]
      when "invited"
        return [ :coordinating, nil ] if @assignment["deadline"] && @row.invitation_due <= Time.current
        [ :invited, @row.taker_id ]
      when "accepted" then [ :accepted, @row.taker_id ]
      when nil, "declined", "withdrawn"
        invalid! if @row.status == "scheduled" || (@row.taker_id && !@assignment["status"])
        [ :coordinating, nil ]
      else invalid!
      end
    end

    def extension(finish, extras)
      return if extras.empty?
      invalid! unless finish
      paid = extras.select { |r| r.payment_status.in?(%w[paid covered]) }.sum do |r|
        minutes = r.details.fetch("extra_minutes")
        invalid! unless minutes.is_a?(Integer) && minutes.positive?
        minutes
      end
      ends = extras.filter_map do |r|
        next unless r.payment_status.in?(%w[unpaid paying]) && (hold = r.details["extra_hold"])
        from, to = %w[start_at end_at].map { |key| time(hold.fetch(key)) }
        invalid! unless from && to && from < to
        to
      end
      [ finish + paid.minutes, *ends ].max
    end

    def time(value) = value && Time.zone.iso8601(value)
    def invalid! = raise(Catalog::Error, "已有预约信息不完整，请核实后重试")
  end
end
