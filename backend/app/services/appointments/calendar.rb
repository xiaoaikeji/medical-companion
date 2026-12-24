module Appointments
  # The same calendar serves both mini programs. A request or proposal alone
  # never reserves a worker. Presence is checked separately, even without staff.
  class Calendar
    # Finished service releases the patient and worker immediately. Only the
    # most recent destination can affect travel to the next appointment.
    def self.for_booking(taker_ids:, patient_id: nil, except: nil)
      facts = self.for(taker_ids: taker_ids, patient_id: patient_id, except: except)
      return facts if taker_ids.empty?

      settings = Directory.booking.settings
      margin = Directory::TRAVEL.keys.map { |key| Directory.travel(settings, key) }.max.minutes
      return facts if margin.zero?

      recent = Order.appointments.where(taker_id: taker_ids, status: %w[pending_completion completed])
        .where("updated_at >= ? AND details#>>'{fulfillment,ended_at}' IS NOT NULL", Time.current - margin)
      recent = recent.where.not(id: except) if except
      recent = recent.select("DISTINCT ON (taker_id) id, taker_id, hospital_id, details#>>'{fulfillment,ended_at}' AS actual_end")
        .order(Arel.sql("taker_id, (details#>>'{fulfillment,ended_at}')::timestamptz DESC, id DESC"))
      recent.each do |order|
        ended = Time.zone.iso8601(order.actual_end)
        next unless ended + margin > Time.current
        facts << { order_id: order.id, state: :ended, taker_id: order.taker_id,
          confirmed_hospital_id: order.hospital_id, actual_end_at: ended }
      end
      facts
    end

    def self.for(taker_ids:, patient_id: nil, except: nil)
      ids = taker_ids.map(&:to_s)
      unresolved = Order.where(status: "cancelled", payment_status: %w[unpaid paying])
        .where("details#>>'{assignment,hold,status}' = 'held'")
      holds = Order.supplements.where(status: "pending_payment").where("details->'extra_hold' IS NOT NULL")
      retained = Order.where(status: "pending_completion").where("orders.id::text IN (?)", holds.select("details->>'parent_order_id'"))
      rows = Order.unfinished.where.not(status: "pending_completion").or(unresolved).or(retained)
      rows = rows.where.not(id: except) if except
      people = rows.where(taker_id: taker_ids).or(rows.where(<<~SQL.squish, ids))
        COALESCE(details#>>'{assignment,coordination,taker_id}',
                 details#>>'{assignment,requested_taker_id}') IN (?)
        AND details#>>'{assignment,hold,status}' = 'held'
      SQL
      people = people.or(rows.where(patient_id: patient_id)) if patient_id
      orders = people.appointments.order(:id).to_a
      return [] if orders.empty?

      extras = Order.for_parents(orders.map(&:id)).where.not(status: "cancelled").group_by { |row| row.details["parent_order_id"].to_s }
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
      if @row.status == "pending_completion"
        hold = extras.select { |r| r.status == "pending_payment" }.sole.details.fetch("extra_hold")
        return { order_id: @row.id, number: @row.order_no, version: @row.lock_version, service_id: @row.service_id,
          patient_id: @row.patient_id, requires_presence: @row.snapshot.fetch("requires_presence"), state: :held,
          taker_id: @row.taker_id, confirmed_hospital_id: @row.hospital_id, start_at: time(hold.fetch("start_at")),
          end_at: time(hold.fetch("end_at")), actual_start_at: nil, actual_end_at: nil, extended_until: nil }
      end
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
      OvertimeLedger.new(@row, extras).reserved_until(finish)
    end

    def time(value) = value && Time.zone.iso8601(value)
    def invalid! = raise(Catalog::Error, "已有预约信息不完整，请核实后重试")
  end
end
