require_relative "appointment_worker"

module AppointmentArrival
  include AppointmentWorker
  Arrival = Appointments::Fulfillment

  def arrival_setup
    @at = @at.change(hour: 9)
    @service.update!(duration: 240, rules: @service.rules.merge("required_documents" => []))
    @taker.update!(profile: { schedule: { weekly: (1..7).index_with { [ { start: "07:00", end: "21:00" } ] } } })
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    @session = appointment_session(@apps.last, @worker)
    @desk = create_authorized_admin!(username: "fulfil_desk", role: "customer_service")
  end

  def booked(card: nil, key: "accepted", at: @at, accept: true)
    intake = Appointments::Intake.new(@a)
    args = { key: key, values: @values.merge(at: at, service_version: @service.lock_version, requested_taker_id: @taker.id) }
    choice = card ? { choice: "card", card_id: card.id, bucket: "office" } : { choice: "coupon", coupon_id: voucher(@service.price).id }
    ticket = intake.preview(**args, **choice).ticket
    row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@b).cover!(row.id, ticket: ticket)
    Appointments::Dispatch.direct!(row.id)
    row.reload
    as_worker { Appointments::Dispatch.respond!(@session, id: row.id, **current(row), answer: :accept) } if accept
    row.reload
  end

  def current(row)
    { attempt: row.assignment.fetch("attempt_no"), version: row.lock_version }
  end

  def exception(row)
    as_worker do
      Arrival.check_in!(@session, row.id, **current(row), note: "已在大厅等候", missing: %w[location photo],
        reason: "室内定位失败，院内禁拍", place: "门诊服务台")
    end
    row.reload
  end

  def handle(row, operation, **args)
    Arrival.handle!(@desk, row.id, version: row.lock_version, operation: operation, checks: Arrival::CHECKS[operation],
      note: "已核对现场双方情况", **args)
  end

  def confirmed(row)
    exception(row)
    handle(row, "approve", arrived_at: Time.zone.iso8601(row.fulfillment["submitted_at"]))
    row.reload
  end

  def read_code(row, session = @a)
    Arrival.code(session, row.id, version: row.lock_version, arrived: true)
  end

  def verify(row, code)
    Arrival.verify!(@session, row.id, **current(row), code: code)
  end
end
