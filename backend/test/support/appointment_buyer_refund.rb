%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative name }

module AppointmentBuyerRefund
  extend ActiveSupport::Concern
  include AppointmentService
  include AppointmentRefundChannel

  Flow = Appointments::Completion

  included do
    setup do
      Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
      @sent = 0
      @version = "v3"
      @reference = "500000000000000000001"
      @values[:service_version] = @service.lock_version
    end
  end

  private

  def events(name) = Log.where(target_type: "Order", target_id: @parent.id, action: "appointment.#{name}")
  def event(name) = events(name).last!
  def copy(log, **changes) = log.dup.tap { |record| record.update!(changes) }
  def resolve(log) = Appointments::BuyerRefundEvidence.resolve(order_id: @parent.id, log_id: log.id)
  def channel_item = @row.reload.refund_items.find { |item| item["refund_no"] == @number }

  def settle_cash(cash)
    lookup { receipt("SUCCESS", cash: cash, query: true) }
    @runner.run!
  end

  def paid_order
    @row = submit
    start(@row, @version)
    notify(@row, data(@row))
    assert_response :success
    @parent = @row.reload
  end

  def cancel_order
    @row = Appointments::Cancellation.request!(@b, @row.id, version: version, reason: "time")
    @number = @row.cancellation_request&.fetch("refund_no")
  end

  def approve_cancellation
    quote = Appointments::RefundReview.preview(@desk, @row.id, changes: {})
    item = Appointments::RefundReview.approve!(@desk, @row.id, ticket: quote.ticket, changes: {}, note: "已核实本单退款方案")
    @amount = item.fetch("amount_cents")
    @runner = Appointments::RefundExecution.new(@row.id, refund_no: @number, http: HttpConnection)
  end

  def completed_service
    serving(cash: true)
    travel_to @at + 5.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@a, @row.id, version: version)
    @parent = @row.reload
  end

  def claim(amount)
    quote = Appointments::ServiceRefund.preview(@a, @row.id, requested_cents: amount)
    Appointments::ServiceRefund.request!(@b, @row.id, ticket: quote["ticket"], reason: "核对实际服务")["refund_no"]
  end

  def review(number, decision: "approve", **changes)
    changes = { "party" => "platform" }.merge(changes.stringify_keys) if decision == "approve"
    args = { number: number, decision: decision, changes: changes }
    quote = Appointments::ServiceRefundReview.preview(@desk, @row.id, **args)
    Appointments::ServiceRefundReview.decide!(@desk, @row.id, **args, ticket: quote.ticket, note: "核实本次售后")
    @number = number
    @amount = channel_item.fetch("amount_cents")
    @runner = Appointments::ServiceRefundExecution.new(@row.id, refund_no: number, http: HttpConnection)
  end

  def used_extra
    serving
    extra = settle(reserve)
    travel_to extra.scheduled_at
    enter(extra)
    travel 60.minutes
    finish(extra)
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@a, @row.id, version: version)
    @parent, @row = @row.reload, extra.reload
    quote = Appointments::OvertimeRefund.preview(@a, @parent.id, segment: @row.id, requested_cents: 2001)
    @number = Appointments::OvertimeRefund.request!(@b, @parent.id, segment: @row.id, ticket: quote["ticket"], reason: "核实加时")["refund_no"]
  end

  def approve_extra
    args = { segment: @row.id, number: @number, changes: { "party" => "platform" } }
    quote = Appointments::OvertimeRefundReview.preview(@desk, @parent.id, **args)
    Appointments::OvertimeRefundReview.decide!(@desk, @parent.id, **args, ticket: quote.ticket, note: "核实加时售后")
    @amount = channel_item.fetch("amount_cents")
    @runner = Appointments::OvertimeRefundExecution.new(@parent.id, segment: @row.id, refund_no: @number, http: HttpConnection)
  end
end
