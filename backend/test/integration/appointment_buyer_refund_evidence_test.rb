require "test_helper"
Sidekiq.testing!(:fake)
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class AppointmentBuyerRefundEvidenceTest < ActionDispatch::IntegrationTest
  include AppointmentService
  include AppointmentRefundChannel

  Evidence = Appointments::BuyerRefundEvidence
  Flow = Appointments::Completion

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
    @sent = 0
    @version = "v3"
    @reference = "500000000000000000001"
    @values[:service_version] = @service.lock_version
  end

  test "service applications from a second app stay with the original buyer and each number has separate stages" do
    completed_service
    first = claim(6000)
    one = event("service_refund")
    second = claim(3500)
    two = event("service_refund")
    request = assert_stage(one, "service", "requested", first)
    refute_equal request.node, assert_stage(two, "service", "requested", second).node
    assert_equal request.node, resolve(copy(one)).node
    review(first, amount: "41.01")
    assert_nil resolve(one)
    assert_nil resolve(event("service_approved"))
    send_once
    assert_nil resolve(event("refund_sent"))
    assert_nil resolve(event("refund_pending"))
    settle_cash(4000)
    assert_equal "processing", @row.reload.refund_status
    success = event("refund_succeeded")
    result = assert_stage(success, "service", "succeeded", first)
    refute_equal request.node, result.node
    assert_equal result.node, resolve(copy(success)).node
    assert_stage(two, "service", "requested", second)
    assert_nil resolve(copy(success, details: success.details.merge("refund_no" => second)))
    assert_nil resolve(copy(success, details: success.details.merge("cents" => 4000)))
    assert_nil resolve(copy(success, source: "user", actor_type: "User", actor_id: @buyer.id))
    notice(receipt("SUCCESS", cash: 4000))
    assert_response :success
    assert_equal result.node, resolve(success).node
    @reference = @reference.next
    review(second)
    send_once
    settle_cash(@amount)
    refute_equal result.node, assert_stage(event("refund_succeeded"), "service", "succeeded", second).node
    assert_equal result.node, resolve(success).node
    assert_equal 2, @sent
  end

  test "a rejected review and an unverified channel result are never final failures" do
    completed_service
    number = claim(8000)
    request = event("service_refund")
    review(number, decision: "reject")
    assert_nil resolve(request)
    assert_nil resolve(event("service_rejected"))
    review(claim(5100))
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_equal "unknown", channel_item["issue"]
    assert_nil resolve(event("refund_sent"))
    lookup { receipt("ABNORMAL") }
    @runner.run!
    assert_equal "abnormal", channel_item["issue"]
    checked = event("refund_checked")
    assert_nil resolve(checked)
    assert_nil resolve(copy(checked, action: "appointment.refund_failed"))
    notice(receipt("CLOSED"))
    assert_response :success
    failed = event("refund_failed")
    result = assert_stage(failed, "service", "failed", @number)
    Appointments::ServiceRefundExecution.follow_up!(@desk, @row.id, version: version, refund_no: @number, action: "service_reapply")
    linked = @row.reload.service_refunds.last
    assert_equal @number, linked["previous_refund_no"]
    refute_equal result.node, assert_stage(event("refund_reapplied"), "service", "requested", linked["refund_no"]).node
    assert_equal result.node, resolve(failed).node
  end

  test "a committed service refund can leave a separate commission task pending" do
    completed_service
    review(claim(15000), commission: "100")
    send_once
    @row.reload.details["commission"]["status"] = "paid"
    @row.update_column(:details, @row.details)
    settle_cash(@amount)
    assert_includes channel_item.fetch("follow_up"), "commission"
    log = event("refund_succeeded")
    assert_stage(log, "service", "succeeded", @number)
    Appointments::ServiceRefundReceipt.flag(@row.payment_no, @number, "mismatch")
    assert_nil resolve(log)
    assert_nil resolve(event("refund_checked"))
  end

  test "service cash must be known and local changes committed even when a matching audit was created" do
    completed_service
    review(claim(8500))
    send_once
    seen = []
    callback = lambda do |log|
      next unless log.action == "appointment.refund_succeeded"
      seen << [ log.id, Evidence.resolve(order_id: log.target_id, log_id: log.id) ]
      raise "audit rollback"
    end
    settle_cash(nil)
    checked = event("refund_checked")
    assert_equal "cash", channel_item["issue"]
    assert_nil resolve(checked)
    begin
      Log.set_callback(:create, :after, callback)
      assert_raises(RuntimeError) { settle_cash(8498) }
    ensure
      Log.skip_callback(:create, :after, callback)
    end
    assert_nil seen.sole.last
    assert_nil Evidence.resolve(order_id: @parent.id, log_id: seen.sole.first)
    assert_nil channel_item["payer_refund_cents"]
    settle_cash(8498)
    assert_nil resolve(checked)
    assert_stage(event("refund_succeeded"), "service", "succeeded", @number)
    assert_equal 1, @sent
  end

  test "cancellation registers only a new refund, approval is not success and closed reapplication gets a new number" do
    paid_order
    cancel_order
    log = event("cancel_confirmed")
    assert_nil resolve(event("cancel_requested"))
    assert_stage(log, "cancellation", "requested", @number)
    assert_nil resolve(copy(log, details: log.details.except("refund_no")))
    assert_nil resolve(copy(log, details: log.details.merge("route" => "pending")))
    assert_nil resolve(copy(log, source: "user", actor_type: "User", actor_id: @other.id))
    approve_cancellation
    assert_nil resolve(log)
    assert_nil resolve(event("refund_approved"))
    send_once { receipt("CLOSED") }
    assert_equal "closed", channel_item["issue"]
    assert_nil resolve(event("refund_checked"))
    notice(receipt("CLOSED", cash: 0))
    assert_response :success
    failed = assert_stage(event("refund_failed"), "cancellation", "failed", @number)
    Appointments::RefundExecution.follow_up!(@desk, @row.id, version: version, refund_no: @number, action: "reapply")
    second = @row.reload.cancellation_request
    assert_equal @number, second["previous_refund_no"]
    refute_equal failed.node, assert_stage(event("refund_reapplied"), "cancellation", "requested", second["refund_no"]).node
    refute_equal @number, second["refund_no"]
  end

  test "no new application is exposed inside a cancelled transaction or after a rollback" do
    paid_order
    log = nil
    Order.transaction(requires_new: true) do
      cancel_order
      log = event("cancel_confirmed")
      assert_equal @number, log.details["refund_no"]
      assert_nil resolve(log)
      raise ActiveRecord::Rollback
    end
    assert_nil resolve(log)
    assert_empty @parent.reload.refund_items
    assert_empty events("cancel_confirmed")
  end

  test "a zero cash booking cancellation registers no refund number" do
    @parent = @row = booked
    cancel_order
    log = event("cancel_confirmed")
    refute log.details.key?("refund_no")
    assert_nil resolve(log)
    assert_empty @row.refund_items
  end

  test "an earlier reservation cannot be guessed from cancellation or reused after registration resumes" do
    paid_order
    prior = { "payment_no" => @row.payment_no, "refund_no" => Payments.generate_number, "amount_cents" => 1000, "status" => "unknown" }
    @row.update!(refund_status: "processing", refund: { items: [ prior ] })
    cancel_order
    log = event("cancel_confirmed")
    refute log.details.key?("refund_no")
    assert_nil resolve(log)
    assert_nil Appointments::CancellationRefund.resume!(@row.id)
    @row.update!(refund: { items: [ prior.merge("status" => "succeeded") ] }, refunded: 1000, refund_status: "partial")
    item = Appointments::CancellationRefund.resume!(@row.id)
    assert_equal item, Appointments::CancellationRefund.resume!(@row.id)
    assert_nil resolve(log)
    assert_stage(events("refund_reserved").sole, "cancellation", "requested", item.fetch("refund_no"))
  end

  test "cancellation needs the recorded original payment and the committed local result including zero cash" do
    paid_order
    cancel_order
    approve_cancellation
    send_once
    settle_cash(0)
    log = event("refund_succeeded")
    assert_stage(log, "cancellation", "succeeded", @number)
    assert_nil resolve(copy(log, details: log.details.merge("kind" => "service")))
    assert_nil resolve(copy(log, status: "failed"))
    assert_nil resolve(copy(log, target_type: "PassPurchase"))
    assert_nil resolve(copy(log, category: "membership"))
    assert_nil resolve(copy(log, target_id: @parent.id + 1))
    assert_nil resolve(copy(log, details: log.details.merge("order_no" => "another")))
    assert_nil resolve(copy(log, details: log.details.merge("refund_no" => Payments.generate_number)))
    original = @row.reload.refund
    [ { "issue" => "mismatch" }, { "payer_refund_cents" => nil }, { "applied" => nil },
      { "transaction_no" => @transaction.next } ].each do |changes|
      @row.update_columns(refund: { "items" => [ original.fetch("items").sole.merge(changes) ] })
      assert_nil resolve(log)
    end
    @row.update_columns(refund: { "items" => original.fetch("items") * 2 })
    assert_nil resolve(log)
    @row.update_columns(refund: original, refunded: 0)
    assert_nil resolve(log)
  end

  test "a confirmed V2 cancellation also uses the original request and its own cash result" do
    @version = "v2"
    paid_order
    cancel_order
    application = assert_stage(event("cancel_confirmed"), "cancellation", "requested", @number)
    approve_cancellation
    send_once
    settle_cash(@amount - 1)
    result = assert_stage(event("refund_succeeded"), "cancellation", "succeeded", @number)
    refute_equal application.node, result.node
  end

  test "a clean check completes only the exact earlier overtime success missing actual cash" do
    used_extra
    request = event("extra_refund")
    assert_stage(request, "overtime", "requested", @number)
    assert_nil Evidence.resolve(order_id: @row.id, log_id: request.id)
    assert_nil resolve(copy(request, details: request.details.merge("number" => @parent.order_no)))
    approve_extra
    assert_nil resolve(request)
    assert_nil resolve(event("extra_approved"))
    send_once
    assert_nil resolve(event("extra_refund_pending"))
    settle_cash(nil)
    pending = event("extra_refund_succeeded")
    assert_equal "cash", pending.details["issue"]
    assert_nil resolve(pending)
    settle_cash(1980)
    checked = event("extra_refund_checked")
    assert_nil resolve(pending)
    success = assert_stage(checked, "overtime", "succeeded", @number)
    assert_equal success.node, resolve(copy(checked)).node
    assert_nil resolve(copy(checked, source: "admin", actor_type: "Admin", actor_id: @desk.id))
    assert_nil resolve(copy(checked, details: checked.details.merge("cash" => @amount)))
    assert_nil resolve(copy(checked, details: checked.details.merge("step" => "failed")))
    assert_nil resolve(copy(checked, details: checked.details.merge("number" => @parent.order_no)))
    assert_equal 1, @sent
  end

  test "a checked event is not standalone success even with a matching complete overtime record" do
    used_extra
    approve_extra
    send_once { receipt("SUCCESS", cash: 1980) }
    assert_nil resolve(event("extra_refund_pending"))
    settle_cash(1980)
    log = event("extra_refund_succeeded")
    assert_stage(log, "overtime", "succeeded", @number)
    partial = log.details.merge("issue" => "cash", "cash" => nil)
    copy(log, details: partial.merge("refund_no" => Payments.generate_number))
    copy(log, details: partial.merge("number" => @parent.order_no))
    assert_nil resolve(copy(log, action: "appointment.extra_refund_checked"))
    @parent.reload.update_columns(details: @parent.details.merge("source" => Order.origin_for(@apps.last)))
    assert_nil resolve(log)
  end

  test "closed overtime belongs to the original buyer and its linked reapplication remains a new request" do
    used_extra
    approve_extra
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    log = event("extra_refund_failed")
    result = assert_stage(log, "overtime", "failed", @number)
    assert_nil resolve(copy(log, action: "appointment.extra_refund_checked"))
    Appointments::OvertimeRefundExecution.follow_up!(@desk, @parent.id, segment: @row.id, version: version,
      refund_no: @number, action: "extra_reapply")
    linked = @row.reload.overtime_refunds.last
    assert_equal @number, linked["previous_refund_no"]
    refute_equal result.node, assert_stage(event("extra_reapplied"), "overtime", "requested", linked["refund_no"]).node
  end

  private

  def events(name) = Log.where(target_type: "Order", target_id: @parent.id, action: "appointment.#{name}")
  def event(name) = events(name).last!
  def copy(log, **changes) = log.dup.tap { |record| record.update!(changes) }
  def resolve(log) = Evidence.resolve(order_id: @parent.id, log_id: log.id)
  def channel_item = @row.reload.refund_items.find { |item| item["refund_no"] == @number }

  def assert_stage(log, kind, stage, number)
    evidence = resolve(log)
    assert evidence, "missing #{kind} #{stage} for #{log.action}"
    assert_equal [ @parent.id, @buyer.id, @apps.first.id, number, kind, stage ],
      evidence.to_h.values_at(:order_id, :user_id, :app_id, :refund_no, :kind, :stage)
    assert_operator evidence.occurred_at, :<=, log.created_at
    evidence
  end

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
