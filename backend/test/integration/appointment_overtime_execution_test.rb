require "test_helper"
require_relative "../support/receipt_task_checks"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class AppointmentOvertimeExecutionTest < ActionDispatch::IntegrationTest
  include ReceiptTaskChecks
  include AppointmentService
  include AppointmentRefundChannel

  Intake = Appointments::OvertimeRefund
  Review = Appointments::OvertimeRefundReview
  Execution = Appointments::OvertimeRefundExecution
  Flow = Appointments::Completion

  test "configured refund sends one approved appointment overtime execution then only queries the original" do
    split
    approve(@first)
    verify_configured_refund(@parent.id, segment: @first.id)
  end

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
    @sent = 0
    @reference = "500000000000000000001"
  end

  def split
    serving(cash: true)
    @first = settle(reserve, setup: false)
    @last = settle(reserve, setup: false)
    travel_to @first.scheduled_at
    enter(@first)
    travel 10.minutes
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
    review(@last, "unused")
    review(@first, "partial")
    [ [ "extra", { segment: @first.id, refund: "35", commission: "20" } ], [ "partial", { refund: "0", commission: "95" } ] ].each do |decision, edits|
      Flow.handle!(@desk, @row.id, version: version, decision: decision, checks: %w[parties service], note: "核实实际情况", **edits)
    end
    @parent = @row.reload
  end

  def used(protocol = "v3", completed: false)
    serving
    @first = reserve
    start(@first, protocol)
    notify(@first, data(@first))
    assert_response :success
    travel_to @first.scheduled_at
    enter(@first)
    travel 60.minutes
    finish(@first)
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@a, @row.id, version: version) if completed
    @parent = @row.reload
  end

  def claim(row, amount)
    q = Intake.preview(@a, @parent.id, segment: row.id, requested_cents: amount)
    Intake.request!(@b, @parent.id, segment: row.id, ticket: q["ticket"], reason: "核对加时服务")["refund_no"]
  end

  def approve(row, amount = nil, number: nil, **changes)
    number ||= claim(row, amount)
    args = { segment: row.id, number: number, changes: { "party" => "platform" }.merge(changes.stringify_keys) }
    quote = Review.preview(@desk, @parent.id, **args)
    Review.decide!(@desk, @parent.id, **args, ticket: quote.ticket, note: "按协商核实")
    select_item(row, number)
  end

  def select_item(row, number)
    @row, @number = row.reload, number
    @amount = channel_item["amount_cents"]
    @version, @transaction = @row.payment.values_at("version", "transaction_no")
    @runner = Execution.new(@parent.id, segment: row.id, refund_no: number, http: HttpConnection)
    number
  end

  def channel_item = @row.reload.overtime_refunds.find { |item| item["refund_no"] == @number }

  def settle_refund(cash = @amount)
    lookup { receipt("SUCCESS", cash: cash, query: true) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
  end

  def follow(action)
    Execution.follow_up!(@desk, @parent.id, segment: @row.id, version: version, refund_no: @number, action: "extra_#{action}")
  end

  test "ten minutes and an unused hour settle independently and never touch the base fee" do
    split
    original = @parent.attributes.slice("status", "completed_at", "refund", "paid", "payment", "fulfillment")
    one = approve(@first)
    two = approve(@last)
    assert_equal 5000, @amount
    assert_raises(Payments::InvalidResult) { Appointments::RefundExecution.new(@last.id, refund_no: two, http: HttpConnection).run! }
    assert_raises(Payments::InvalidResult) { Execution.new(@parent.id, segment: @last.id, refund_no: one, http: HttpConnection).run! }
    select_item(@first, one)
    assert_equal 3500, @amount
    send_once
    select_item(@last, two)
    assert_raises(Payments::Unavailable) { @runner.run! }
    assert_nil channel_item["attempted"]
    select_item(@first, one)
    settle_refund(3450)
    assert_equal 3450, channel_item["payer_refund_cents"]
    assert_equal [ "pending", 2000 ], @row.details["commission"].values_at("status", "cents")
    assert_equal 0, @last.reload.refunded
    @reference = @reference.next
    select_item(@last, two)
    send_once
    settle_refund
    assert_equal "void", channel_item.dig("applied", "commission", "commission_action")
    assert_nil @last.reload.details["commission"]
    assert_equal [ 29800, 3500, 5000 ], [ @parent.paid, @first.reload.refunded, @last.refunded ]
    assert_equal original, @parent.reload.attributes.slice(*original.keys)
    assert_equal 9500, @parent.details.dig("commission", "cents")
    travel 3.days
    assert_equal :ineligible, AppointmentCommissionWorker.new.perform(@last.id)
    assert_equal :paid, AppointmentCommissionWorker.new.perform(@first.id)
    assert_equal :paid, AppointmentCommissionWorker.new.perform(@parent.id)
    assert_equal 11500, @worker.reload.balance
    assert_equal 2, @sent
  end

  %w[v2 v3].each do |protocol|
    test "#{protocol} one submission, original query, verified duplicate and reserved confirmation time" do
      used(protocol)
      travel 2.hours
      approve(@first, 2300, amount: "20.01", commission: "12")
      send_once
      travel 1.hour
      settle_refund(1980)
      before = channel_item.deep_dup
      assert_equal 2001, @row.refunded
      assert_equal 1980, Intake.history(@a, @parent.id, segment: @row.id).sole["payer_refund_cents"]
      lookup { receipt("SUCCESS", cash: 1980, query: true) } if protocol == "v2"
      notice(receipt("SUCCESS", cash: 1980))
      assert_response :success
      @runner.run!
      assert_equal before, channel_item
      assert_equal 1, @sent
      assert_in_delta 22.hours, Time.zone.iso8601(@parent.reload.fulfillment["completion_due_at"]) - Time.current, 1
      Flow.confirm!(@a, @parent.id, version: @parent.lock_version)
      assert_equal [ "pending", 1200 ], @row.reload.details["commission"].values_at("status", "cents")
    end
  end

  test "order overview and extra refund facts pair labels with values, only reviewed cards are staged" do
    used(completed: true)
    number = claim(@first, 2000)
    sign_in @desk
    card = "#extra-refund-#{number}"
    get admins_order_path(@parent, segment: @first.id, extra_number: number, extra_decision: "approve")
    assert_response :ok
    overview = "section[aria-label='预约订单概览']"
    assert_select "#{overview} dl.admin-detail-fields > .admin-detail-field", count: 4
    assert_select "#{overview} dd [data-list-text][data-bs-toggle='tooltip']", count: 2
    assert_select "#{overview} dd > span.d-block", text: /##{@parent.taker_id}\z/
    assert_select "#{card} [data-field-group]", count: 1
    assert_select "#{card} h4", count: 0
    assert_select "#{card} dt", text: "当前上限"
    assert_select "#extra-review [data-panel='1'] .bg-gray-50 .admin-detail-field", count: 4
    assert_select "#extra-review [data-panel='2'] .admin-detail-field dt", text: "本段履行"
    assert_select "#extra-review [data-panel='2'] .admin-detail-field dt", text: "本段支付单号"
    assert_select "#extra-review [data-panel='3'] aside .admin-detail-field dt", text: "申请理由"
    assert_select "#extra-review [data-panel='3'] aside .admin-detail-field dt", text: "申请金额"
    get admins_order_path(@parent, segment: @first.id, extra_number: number, extra_decision: "reject")
    assert_select "#extra-review .bg-gray-50 .admin-detail-field", count: 4
    approve(@first, number: number, commission: "15")
    send_once
    settle_refund
    get admins_order_path(@parent)
    assert_equal %w[申请信息 审核处理 退款结果], css_select("#{card} [data-field-group]").map { |group| group["data-field-group"] }
    { "申请信息" => %w[退款单号 申请时间 申请金额 申请时建议 申请理由],
      "审核处理" => %w[核准金额 责任归属 经办人 办理时间 办理理由 佣金方案],
      "退款结果" => %w[发起时间 核实时间 本次实退现金] }.each do |stage, labels|
      labels.each { |label| assert_select "#{card} [data-field-group='#{stage}'] dt", text: label }
    end
  end
  test "an unused segment keeps its fixed refund in a labelled readonly field" do
    split
    number = claim(@last, nil)
    sign_in @desk
    get admins_order_path(@parent, segment: @last.id, extra_number: number, extra_decision: "approve")
    assert_select "#extra-review label.form-label[for='extra-fixed-amount']", text: "拟退金额"
    assert_select ".user-select-none > #extra-fixed-amount.form-control.pe-none[disabled][value='50']:not([name]):not([readonly])", count: 1
    assert_select "[id='extra-fixed-amount']", count: 1
    assert_select "#extra-review [name='extra_review[amount]']", count: 0
    assert_select "#overtime details .timeline-event-card", text: /补款单 #{@last.order_no} · 退款单 #{number}/
  end
  test "closed without refund creates one new linked application and preserves the failed request" do
    used(completed: true)
    approve(@first, 3100, amount: "28")
    send_once
    assert_raises(Catalog::Error) { follow("reapply") }
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal "failed", channel_item["status"]
    assert_equal [ 0, "none" ], @row.values_at(:refunded, :refund_status)
    assert_equal "pending", @row.details.dig("commission", "status")
    follow("reapply")
    assert_raises(Catalog::Error) { follow("reapply") }
    next_item = @row.reload.overtime_refunds.last
    assert_equal [ @number, "requested", 2800, @desk.id ], next_item.values_at("previous_refund_no", "status", "amount_cents", "reapplied_by")
    refute_equal @number, next_item["refund_no"]
    sign_in @desk
    get admins_order_path(@row.parent_order_id, segment: @row.id, extra_number: next_item["refund_no"], extra_decision: "approve")
    assert_response :ok
    assert_select "#extra-review [data-panel]", count: 3
    assert_select "#extra_review_number[value=?]", next_item["refund_no"]
    assert_select "#extra_review_amount[value='28']"
    get admins_order_path(@row.parent_order_id, segment: @row.id, extra_number: @number, extra_decision: "approve")
    assert_select "#extra-review", count: 0
    assert_equal "requested", @row.reload.overtime_refunds.last["status"]
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :bad_request
    assert_equal "mismatch", channel_item["issue"]
    assert_equal 0, @row.refunded
    assert_equal 1, @sent
  end

  test "successful cash survives a later conflict and only a matching unpaid commission can be retried" do
    used(completed: true)
    approve(@first, 2000, commission: "15")
    send_once
    @row.reload.details["commission"]["status"] = "paid"
    @row.update_column(:details, @row.details) # Simulate an inconsistent external legacy write.
    settle_refund
    assert_equal [ "paid", 5000 ], @row.details["commission"].values_at("status", "cents")
    assert_equal 2000, @row.refunded
    assert channel_item["follow_up"].present?
    assert_not follow("restore")
    assert_receipt_progress "difference"
    check_receipt_link("remedies", "overtime", @number, "extra-refund-#{@number}")
    @row.reload.details["commission"]["status"] = "paused"
    @row.update_column(:details, @row.details) # Simulate an inconsistent external legacy write.
    assert follow("restore")
    assert_equal [ "pending", 1500 ], @row.reload.details["commission"].values_at("status", "cents")
    assert_receipt_progress
    assert_raises(Catalog::Error) { follow("restore") }
    assert_equal 1, @sent
  end

  test "two adjusted amounts keep their own reservations through timeout, not found and abnormal" do
    used
    first = claim(@first, 3200)
    second = claim(@first, 1800)
    approve(@first, number: first, amount: "29.99", commission: "20")
    approve(@first, number: second, amount: "12.01", commission: "20")
    assert_raises(Payments::Unavailable) { @runner.run! }
    select_item(@first, first)
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_equal "unknown", channel_item["issue"]
    assert_equal 800, Intake.preview(@a, @parent.id, segment: @row.id)["ceiling_cents"]
    select_item(@first, second)
    assert_raises(Payments::Unavailable) { @runner.run! }
    select_item(@first, first)
    lookup { receipt("ABNORMAL") }
    @runner.run!
    assert_equal "abnormal", channel_item["issue"]
    sign_in @desk
    get admins_orders_path(extra: "processing")
    assert_not_includes response.body, @parent.order_no
    get admins_orders_path(extra: "verify")
    assert_includes response.body, @parent.order_no
    assert_equal 0, @row.refunded
    settle_refund
    assert_equal 2999, @row.refunded
    assert_equal "processing", @row.refund_status
    select_item(@first, second)
    @reference = @reference.next
    send_once
    settle_refund
    assert_equal [ "partial", 4200 ], @row.values_at(:refund_status, :refunded)
    assert_equal 2000, channel_item.dig("applied", "commission", "commission_cents")
    assert_equal 2, @sent
  end

  test "same amount cannot cross segments, even with a signed notice and previously bound receipt" do
    split
    first = approve(@first, 5000)
    send_once
    settle_refund
    original = channel_item.deep_dup
    approve(@last)
    assert_raises(Payments::InvalidResult) { send_once }
    assert_equal "mismatch", channel_item["issue"]
    assert_nil channel_item["channel_refund_no"]
    @reference = @reference.next
    notice(receipt("SUCCESS", cash: 5000).merge("transaction_id" => @first.payment["transaction_no"]))
    assert_response :bad_request
    assert_equal 0, @last.reload.refunded
    [ { "appid" => @apps.last.appid }, { "out_trade_no" => @first.payment_no },
      { "out_refund_no" => first }, { "mchid" => "110" },
      { "amount" => { "total" => 5000, "refund" => 4999, "currency" => "CNY" } },
      { "amount" => { "total" => 5000, "refund" => 5000, "currency" => "USD" } } ].each do |bad|
      lookup { receipt("SUCCESS").merge(bad) }
      assert_raises(Payments::InvalidResult) { @runner.run! }
      assert_equal 0, @last.reload.refunded
    end
    notice(receipt("SUCCESS", cash: @amount), bad: true)
    assert_response :bad_request
    settle_refund
    notice(receipt("ABNORMAL"))
    assert_response :success
    assert_equal "succeeded", channel_item["status"]
    assert_equal original, @first.reload.overtime_refunds.sole
    assert_equal 2, @sent
  end

  test "receipt and attempt logs roll back separately and recovery only queries the attempted refund" do
    used(completed: true)
    approve(@first, 2300, commission: "8")
    audit_failure("sent") { @runner.run! }
    assert_nil channel_item["attempted"]
    send_once
    lookup { receipt("SUCCESS", cash: @amount) }
    audit_failure("succeeded") { @runner.run! }
    assert_equal "processing", channel_item["status"]
    assert_equal [ 0, 5000 ], [ @row.refunded, @row.details.dig("commission", "cents") ]
    @runner.run!
    assert_equal [ 2300, 800 ], [ @row.reload.refunded, @row.details.dig("commission", "cents") ]
    assert_equal 1, @sent
    notice(receipt("CLOSED"))
    assert_response :bad_request
    assert_equal [ "succeeded", "mismatch" ], channel_item.values_at("status", "issue")
    assert_equal [ 2300, "paused" ], [ @row.refunded, @row.details.dig("commission", "status") ]
    settle_refund
    assert_equal [ 2300, "pending" ], [ @row.refunded, @row.details.dig("commission", "status") ]
    assert_equal 1, @sent
    assert_equal 1, Log.where(action: "appointment.extra_refund_succeeded", target_id: @parent.id).count
    refute_includes Log.where(target_id: @parent.id).pluck(:details).to_s, "按协商核实"
  end

  test "stale usage, settlement, account and reviewer block before dispatch but not a valid receipt" do
    split
    approve(@first)
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { @runner.run! }
    @desk.update!(enabled: true)
    assert_equal "blocked", channel_item["issue"]
    @apps.last.update!(status: "disabled")
    assert_raises(Catalog::Error) { @runner.run! }
    @apps.last.update!(status: "active")
    @row.reload.details["extra_review"]["commission_cents"] = 1900
    @row.save!
    assert_raises(Catalog::Error) { @runner.run! }
    @row.reload.details["extra_review"]["commission_cents"] = 2000
    @row.details["commission"]["status"] = "paid"
    @row.update_column(:details, @row.details) # Simulate an inconsistent external legacy write.
    assert_raises(Catalog::Error) { @runner.run! }
    @row.reload.details["commission"]["status"] = "paused"
    @row.update_column(:details, @row.details) # Simulate an inconsistent external legacy write.
    assert_equal 0, @sent
    send_once
    @desk.update!(enabled: false)
    settle_refund
    assert_equal 3500, @row.refunded
    assert_raises(Patients::Denied) { follow("restore") }
  end

  test "a complaint on this segment and a separate parent dispute keep the original remaining time" do
    used
    travel 1.hour
    approve(@first, 1800)
    send_once
    travel 2.hours
    @row.reload.update!(details: @row.details.merge("complaints" => [ { "submitted_at" => Time.current.iso8601 } ]))
    @parent.reload.update!(details: @parent.details.merge("disputes" => [ { "submitted_at" => Time.current.iso8601 } ]))
    settle_refund
    assert channel_item["follow_up"].present?
    assert_equal 1800, @row.refunded
    assert_includes @parent.reload.fulfillment["completion_blocks"], "extra"
    @row.update!(details: @row.details.except("complaints"))
    assert follow("restore")
    assert_equal [ "disputes" ], @parent.reload.fulfillment["completion_blocks"]
    @parent.update!(details: @parent.details.except("disputes"))
    Flow.recheck!(@parent.id)
    assert_in_delta 23.hours, Time.zone.iso8601(@parent.reload.fulfillment["completion_due_at"]) - Time.current, 1
  end

  test "paid commissions remain proposals and no cash is assumed before confirmation" do
    used(completed: true)
    travel 3.days
    assert_equal :paid, AppointmentCommissionWorker.new.perform(@first.id)
    @first.reload
    approve(@first, 900, commission: "20")
    send_once
    settle_refund(nil)
    assert_equal "cash", channel_item["issue"]
    assert_equal "proposal", channel_item.dig("applied", "commission", "commission_action")
    settle_refund(850)
    assert_nil channel_item["issue"]
    assert_equal 900, @row.refunded
    assert_equal [ "paid", 5000 ], @row.details["commission"].values_at("status", "cents")
    assert_equal 1, @sent
  end

  test "follow up requires segment, active handling grant and current version across all three contexts" do
    split
    approve(@last)
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    sign_in @desk
    contexts = [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ]
    contexts.each do |origin|
      get admins_orders_path(origin.merge(extra: "failed", q: @last.order_no))
      assert_response :ok
      assert_includes response.body, @parent.order_no
      get admins_order_path(@parent, origin)
      assert_response :ok
      assert_select "#extra-follow-#{@number} input[name=segment][value=?]", @last.id.to_s
      assert_select "a[href*='refund_records']", count: 0
    end
    get admins_refund_records_path
    assert_response :forbidden
    context = contexts.last.merge(page: 2, extra: "failed")
    path = refund_follow_up_admins_order_path(@parent, context)
    data = { operation: "extra_reapply", version: version, segment: @last.id, refund_no: @number }
    post path, params: data.merge(version: version - 1)
    assert_equal 1, @row.reload.refund_items.size
    post path, params: data.merge(segment: @first.id, version: @first.reload.lock_version)
    assert_empty @first.reload.refund_items
    post path, params: data
    assert_redirected_to admins_order_path(@parent, context.merge(anchor: "extra-refund-#{@number}"))
    post path, params: data
    assert_equal 2, @row.reload.refund_items.size
    sign_in create_authorized_admin!(username: "extra_finance")
    get admins_refund_records_path(q: @parent.order_no)
    assert_response :ok
    assert_includes response.body, "第 2 段"
    assert_not_includes response.body, "核对加时服务"
    assert_select "a[href=?]", admins_order_path(@parent, anchor: "extra-refund-#{@number}")
    get admins_payment_records_path(q: @last.order_no)
    assert_response :ok
    assert_includes response.body, "第 2 段"
    assert_select "a[href=?]", admins_order_path(@parent, anchor: "extra-#{@last.id}")
  end

  private

  def audit_failure(event)
    callback = ->(log) { raise "audit" if log.action == "appointment.extra_refund_#{event}" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { yield }
  ensure
    Log.skip_callback(:create, :before, callback)
  end
end
