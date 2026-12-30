require "test_helper"
require_relative "../support/receipt_task_checks"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class AppointmentServiceExecutionTest < ActionDispatch::IntegrationTest
  include ReceiptTaskChecks
  include AppointmentService
  include AppointmentRefundChannel
  Review = Appointments::ServiceRefundReview
  Execution = Appointments::ServiceRefundExecution
  Flow = Appointments::Completion
  Refund = Appointments::ServiceRefund

  test "configured refund sends one approved appointment service execution then only queries the original" do
    service
    approve(9000)
    verify_configured_refund
  end

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, settle_days: 3 })
    @sent = 0
    @reference = "500000000000000000001"
  end

  def service(version: "v3", completed: true, discounted: false, interrupted: false)
    @version = version
    inputs = {}
    if discounted
      @service.update!(price: 24000)
      grant_points(1000)
      @coupon = voucher(3000)
      inputs = { choice: "coupon", coupon_id: @coupon.id, use_points: true }
    end
    @values[:service_version] = @service.lock_version
    @row = submit(**inputs)
    start(@row, version)
    notify(@row, data(@row))
    assert_response :success
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    begin_service
    travel_to @at + 5.hours
    if interrupted
      as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "临时停诊") }
      Flow.handle!(@desk, @row.id, version: self.version, decision: "partial", checks: %w[parties service],
        note: "已核实服务时段并达成一致", refund: "125", commission: "120")
    else
      as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
      Flow.confirm!(@a, @row.id, version: self.version) if completed
    end
    @row.reload
  end

  def claim(amount)
    quote = Refund.preview(@a, @row.id, requested_cents: amount)
    Refund.request!(@b, @row.id, ticket: quote["ticket"], reason: "请核对实际服务")["refund_no"]
  end

  def approve(amount, number: nil, **changes)
    edits = { "party" => "platform" }.merge(changes.stringify_keys)
    number ||= claim(amount)
    quote = Review.preview(@desk, @row.id, number: number, changes: edits)
    Review.decide!(@desk, @row.id, number: number, ticket: quote.ticket, changes: edits, note: "核对实际服务后确认")
    select_item(number)
  end

  def select_item(number)
    @number = number
    @amount = channel_item["amount_cents"]
    @runner = Execution.new(@row.id, refund_no: @number, http: HttpConnection)
    number
  end

  def channel_item = @row.reload.service_refunds.find { |row| row["refund_no"] == @number }
  def account = Memberships::Account.read(@buyer)

  def settle_refund(cash = @amount)
    lookup { receipt("SUCCESS", cash: cash, query: true) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
  end

  %w[v2 v3].each do |version|
    test "#{version} serial refunds use exact amounts, retain actual service and do not double credit" do
      service(version: version)
      time = @row.completed_at
      due = @row.fulfillment["review_due_at"]
      approve(9000)
      assert_raises(Payments::InvalidResult) { Appointments::RefundExecution.new(@row.id, refund_no: @number, http: HttpConnection).run! }
      send_once
      assert_equal "processing", channel_item["status"]
      other = claim(24999)
      q = Review.preview(@desk, @row.id, number: other)
      assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, number: other, ticket: q.ticket) }
      settle_refund
      assert_empty channel_item["follow_up"]
      assert_equal [ 9000, "processing" ], @row.values_at(:refunded, :refund_status)
      assert_equal [ 1, 20800 ], account.progress.values_at("count", "amount")
      @reference = @reference.next
      approve(nil, number: other)
      assert_equal 20800, @amount
      send_once
      settle_refund(20790)
      result = channel_item.deep_dup
      assert_empty result["follow_up"]
      assert_equal "full", @row.refund_status
      assert_equal 29800, @row.refunded
      assert_equal 29790, @row.service_refunds.sum { |r| r["payer_refund_cents"] }
      assert_equal [ 0, 0 ], account.progress.values_at("count", "amount")
      lookup { receipt("SUCCESS", cash: 20790, query: true) } if version == "v2"
      notice(receipt("SUCCESS", cash: 20790))
      assert_response :success
      assert_equal result, channel_item
      assert_equal [ "completed", time, due ], [ @row.status, @row.completed_at, @row.fulfillment["review_due_at"] ]
      assert_equal 2, @sent
      assert_equal "pending", @row.details.dig("commission", "status")
    end
  end

  test "approved early point and coupon return, partial waiver, later cumulative full refund" do
    service(discounted: true)
    approve(5000, revoke_points: "35", return_points: "550", coupon_action: "return", commission: "150")
    send_once
    settle_refund
    assert_empty channel_item["follow_up"]
    assert_equal 15, channel_item.dig("applied", "grant", "waived")
    assert_equal 715, @buyer.reload.points
    assert_equal "available", @coupon.reload.state
    assert_equal 15000, @row.details.dig("commission", "cents")
    @reference = @reference.next
    approve(15000)
    plan = channel_item.dig("approval", "actions")
    assert_equal [ 450, 150, "none" ], plan.values_at("return_points", "revoke_points", "coupon_action")
    send_once
    settle_refund
    assert_empty channel_item["follow_up"]
    assert_equal 1015, @buyer.reload.points
    assert_equal 1, @coupon.marketing_events.where(action: "return").count
    travel 3.days
    assert_equal :paid, AppointmentCommissionWorker.new.perform(@row.id)
    assert_equal 15000, Fund.find_by!(order: @row).amount
  end

  test "waiting for completion resumes remaining time and credits only later net earnings" do
    service(completed: false)
    travel 2.hours
    approve(9800, commission: "125")
    send_once
    travel 2.hours
    settle_refund
    assert_empty channel_item["follow_up"]
    assert_in_delta 22.hours, Time.zone.iso8601(@row.fulfillment["completion_due_at"]) - Time.current, 1
    assert_equal 0, @buyer.reload.points
    Flow.confirm!(@a, @row.id, version: version)
    assert_equal 200, @buyer.reload.points
    assert_equal 20000, account.progress["amount"]
    assert_equal [ "pending", 12500 ], @row.reload.details["commission"].values_at("status", "cents")
    travel 3.days
    assert_equal :paid, AppointmentCommissionWorker.new.perform(@row.id)
    assert_equal 12500, @worker.reload.balance
  end

  def follow(operation)
    Execution.follow_up!(@desk, @row.id, version: version, refund_no: @number, action: "service_#{operation}")
  end

  test "only a verified close frees its share and creates one linked, unapproved successor" do
    service
    approve(6000, amount: "41.01")
    send_once
    assert_raises(Catalog::Error) { follow("reapply") }
    notice(receipt("CLOSED"))
    assert_response :success
    old = channel_item.deep_dup
    assert_equal [ "failed", "CLOSED" ], old.values_at("status", "channel_state")
    assert_receipt_progress "reapply"
    follow("reapply")
    assert_raises(Catalog::Error) { follow("reapply") }
    successor = @row.reload.service_refunds.last
    assert_equal [ "requested", 4101, @number, @desk.id ], successor.values_at("status", "amount_cents", "previous_refund_no", "reapplied_by")
    refute_equal @number, successor["refund_no"]
    assert_nil successor["approval"]
    assert_receipt_progress
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :bad_request
    assert_equal "mismatch", channel_item["issue"]
    assert_raises(Catalog::Error) { Review.preview(@desk, @row.id, number: successor["refund_no"]) }
    assert_equal 0, @row.refunded
    assert_equal 1, @sent
  end

  test "service refund cards group facts by stage and keep only the stages that have them" do
    service
    paid = claim(3800)
    approve(nil, number: paid)
    send_once
    settle_refund
    rejected = claim(1800)
    quote = Review.preview(@desk, @row.id, number: rejected, decision: "reject")
    Review.decide!(@desk, @row.id, number: rejected, ticket: quote.ticket, decision: "reject", note: "核对实际服务后确认")
    pending = claim(2000)
    sign_in @desk
    get admins_order_path(@row)
    stages = ->(number) { css_select("#service-refund-#{number} [data-field-group]").map { _1["data-field-group"] } }
    assert_equal %w[申请信息 审核处理], stages.call(pending)
    assert_equal %w[申请信息 审核处理], stages.call(rejected)
    assert_equal %w[申请信息 审核处理 退款结果], stages.call(paid)
    assert_select "#service-refund-#{pending} [data-field-group='审核处理'] dt", text: "当前上限"
    assert_select "#service-refund-#{rejected} dt", text: "核准金额", count: 0
    assert_select "#service-refund-#{paid} [data-field-group='审核处理'] dt", text: "核准金额"
    %w[微信退款号 本次实退现金].each { |label| assert_select "#service-refund-#{paid} [data-field-group='退款结果'] dt", text: label }
    [ pending, rejected, paid ].each do |number|
      labels = css_select("#service-refund-#{number} dt").map { _1.text.strip }
      assert_equal labels.uniq, labels
    end
  end
  test "two adjusted applications serialize even after an ambiguous attempt" do
    service
    first = claim(6000)
    second = claim(3500)
    approve(nil, number: first, amount: "41.01")
    approve(nil, number: second, amount: "30")
    assert_raises(Payments::Unavailable) { @runner.run! }
    select_item(first)
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_equal "unknown", channel_item["issue"]
    select_item(second)
    assert_equal [ first ], assert_receipt_progress("unknown").map(&:task_no)
    assert_raises(Payments::Unavailable) { @runner.run! }
    select_item(first)
    lookup { receipt("ABNORMAL") }
    @runner.run!
    assert_equal "abnormal", channel_item["issue"]
    assert_equal [ first ], assert_receipt_progress("verify").map(&:task_no)
    check_receipt_link("refunds", "service", first, "service-refund-#{first}")
    settle_refund
    assert_equal "processing", @row.refund_status
    select_item(second)
    @reference = @reference.next
    send_once
    settle_refund
    assert_equal 7101, @row.refunded
    assert_empty channel_item["follow_up"]
    assert_receipt_progress
    assert_equal 226, @buyer.reload.points
    assert_equal 2, @sent
    [ first, second ].each { |number| Appointments::ServiceRefundReceipt.flag(@row.payment_no, number, "mismatch") }
    assert_equal [ first, second ].sort, assert_receipt_progress("verify", "verify").map(&:task_no).sort
  end

  test "cash audit rollback recovers by lookup only, including original membership and grant" do
    service(discounted: true)
    approve(20000)
    send_once
    callback = ->(log) { raise "audit" if log.action == "appointment.refund_succeeded" }
    begin
      Log.set_callback(:create, :before, callback)
      lookup { receipt("SUCCESS", cash: @amount) }
      assert_raises(RuntimeError) { @runner.run! }
      assert_equal "processing", channel_item["status"]
      assert_equal 0, @row.refunded
      assert_equal 200, @buyer.reload.points
      assert_equal "used", @coupon.reload.state
      assert_equal 20000, account.progress["amount"]
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
    assert_equal 1000, @buyer.reload.points
    assert_equal "available", @coupon.reload.state
    assert_equal 0, account.progress["amount"]
    assert_equal 1, @sent
  end

  test "voucher conflict preserves cash and completed effects and only retries the missing action" do
    service(discounted: true)
    approve(20000)
    send_once
    @coupon.reload.update!(order_number: "different")
    settle_refund
    assert_equal [ "coupon" ], channel_item["follow_up"].keys
    before = channel_item["applied"].deep_dup
    assert_equal 1000, @buyer.reload.points
    refute follow("benefits")
    @coupon.update!(order_number: @row.order_no)
    assert follow("benefits")
    assert_equal "available", @coupon.reload.state
    assert_empty channel_item["follow_up"]
    assert_equal before, channel_item["applied"].except("coupon")
    assert_raises(Catalog::Error) { follow("benefits") }
    assert_equal 1, PointOperation.where(kind: "return", number: @number).count
    assert_equal 1, @sent
  end

  test "a new qualification or a paid commission does not overwrite the cash success" do
    service
    approve(15000, commission: "100")
    send_once
    admin = create_authorized_admin!(username: "member_publisher")
    level = { "code" => "silver", "name" => "银卡", "enabled" => true, "rank" => 1, "auto" => true,
      "count" => 1, "amount" => 20000 }
    Memberships::Rules.publish!(actor: admin, version: Memberships::Rules.current.version, levels: [ level ],
      basis: "amount", mode: "difference", reason: "设置消费门槛")
    Memberships::Account.write(@buyer) { |writer| writer.promote!("new_policy") }
    @row.reload.details["commission"]["status"] = "paid"
    @row.update_column(:details, @row.details) # Simulate an inconsistent external legacy write.
    settle_refund
    assert_equal %w[commission level], channel_item["follow_up"].keys.sort
    assert_receipt_progress "difference"
    assert_equal [ "paid", 23840 ], @row.details["commission"].values_at("status", "cents")
    assert_equal "silver", account.level["code"]
    assert_equal 14800, account.progress["amount"]
    refute follow("benefits")
    assert_equal 15000, @row.reload.refunded
  end

  test "unresolved complaint holds the original clock even after success" do
    service(completed: false)
    travel 2.hours
    approve(8000)
    send_once
    @row.reload.update!(details: @row.details.merge("complaints" => [ { "submitted_at" => Time.current.iso8601 } ]))
    settle_refund
    assert_equal [ "complaints" ], @row.fulfillment["completion_blocks"]
    assert_equal 79200, @row.fulfillment["completion_remaining_seconds"]
    travel 2.hours
    @row.update!(details: @row.details.except("complaints"))
    Flow.recheck!(@row.id)
    assert_in_delta 22.hours, Time.zone.iso8601(@row.reload.fulfillment["completion_due_at"]) - Time.current, 1
  end

  test "zero paid termination shows a locked refund and posts one zero" do
    serving
    travel 2.hours
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "临时停诊") }
    sign_in @desk
    get admins_order_path(@row)
    dialog = "#termination-partial-#{@row.id}"
    assert_select "#{dialog} #termination-partial-#{@row.id}-refund.form-control[disabled][value='0']:not([name]):not([readonly])"
    assert_select "#{dialog} input[name='termination[refund]']", count: 1
    assert_select "#{dialog} input[type=hidden][name='termination[refund]'][value='0']:not([id])"
    assert_select "#{dialog} #termination-partial-#{@row.id}-commission[required]:not([disabled]):not([readonly])"
    post termination_admins_order_path(@row), params: { version: self.version, termination: { decision: "partial",
      refund: "0", commission: "70", review_note: "已核实服务时段", checks: %w[parties service] } }
    assert_nil flash[:alert]
    assert_equal "completed", @row.reload.status
  end
  test "interruption, agreed amount and review dates survive settlement" do
    service(interrupted: true)
    at = @row.completed_at
    record = @row.fulfillment["termination"].deep_dup
    approve(nil)
    assert_equal 12500, @amount
    send_once
    settle_refund
    Flow.recheck!(@row.id)
    assert_equal at, @row.reload.completed_at
    assert_equal record, @row.fulfillment["termination"]
    assert_equal 12000, @row.details.dig("commission", "cents")
    assert_equal 17300, account.progress["amount"]
  end

  test "no send on stale receipt, a disabled reviewer, changed benefits or dispute" do
    service(discounted: true)
    approve(16000)
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { @runner.run! }
    @desk.update!(enabled: true)
    assert_equal "blocked", channel_item["issue"]
    @row.update!(details: @row.details.merge("risks" => [ { "submitted_at" => Time.current.iso8601 } ]))
    assert_raises(Catalog::Error) { @runner.run! }
    @row.reload.update!(details: @row.details.except("risks"))
    @coupon.update!(order_number: "changed")
    assert_raises(Catalog::Error) { @runner.run! }
    assert_nil channel_item["attempted"]
    @coupon.update!(order_number: @row.order_no)
    @row.update!(payment: @row.payment.merge("issue" => "cash"))
    assert_raises(Catalog::Error) { @runner.run! }
    assert_equal 0, @sent
  end

  test "a signed wrong original, currency, number, amount or merchant cannot settle" do
    service
    approve(5000)
    send_once
    [ { "appid" => @apps.last.appid }, { "out_trade_no" => Payments.generate_number },
      { "transaction_id" => "314159" }, { "out_refund_no" => Payments.generate_number },
      { "refund_id" => "314159" }, { "mchid" => "110" },
      { "amount" => { "total" => @row.paid, "refund" => 5001, "currency" => "CNY" } },
      { "amount" => { "total" => @row.paid, "refund" => @amount, "currency" => "USD" } } ].each do |bad|
      lookup { receipt("SUCCESS").merge(bad) }
      assert_raises(Payments::InvalidResult) { @runner.run! }
      assert_equal "processing", channel_item["status"]
      assert_equal 0, @row.refunded
    end
    notice(receipt("SUCCESS", cash: @amount), bad: true)
    assert_response :bad_request
    settle_refund
    # PROCESSING is a query result, not a supported V3 notification.
    notice(receipt("PROCESSING"))
    assert_response :bad_request
    notice(receipt("ABNORMAL"))
    assert_response :success
    assert_equal "succeeded", channel_item["status"]
    assert_nil channel_item["issue"]
    assert_equal 5000, @row.reload.refunded
    assert_equal 1, @sent
  end

  test "the originating account and the approving role must still be authorized before dispatch" do
    service
    approve(2000)
    @apps.last.update!(status: "disabled")
    assert_raises(Catalog::Error) { @runner.run! }
    @apps.last.update!(status: "active")
    setting = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    setting.update!(settings: setting.settings.merge("app_ids" => [ @apps.last.id ]))
    assert_raises(Patients::Denied) { @runner.run! }
    refute channel_item["attempted"]
    assert_equal "blocked", channel_item["issue"]
    assert_equal 0, @sent
  end

  test "a previous payment cannot reuse a different order's channel receipt" do
    service
    approve(5000)
    other = submit(key: "distinct", at: @at + 2.days)
    other.update!(payment_no: Payments.generate_number, payment: @row.payment.except("transaction_no", "paid_at", "paid_cents"),
      refund: { items: [ { refund_no: Payments.generate_number, channel_refund_no: @reference } ] })
    assert_raises(Payments::InvalidResult) { send_once }
    assert_equal "mismatch", channel_item["issue"]
    assert_equal 0, @row.refunded
    assert_nil channel_item["channel_refund_no"]
  end

  test "same merchant cannot reuse the first receipt against a different application on the same order" do
    service
    approve(2000)
    send_once
    settle_refund
    approve(2500)
    assert_raises(Payments::InvalidResult) { send_once }
    assert_equal "mismatch", channel_item["issue"]
    assert_equal 2000, @row.refunded
    assert_equal "processing", @row.refund_status
  end

  test "a new default voucher entitlement after a prior approval requires verification before another send" do
    service(discounted: true)
    first = approve(5000)
    second = approve(15000)
    select_item(first)
    send_once
    settle_refund
    select_item(second)
    assert_raises(Catalog::Error) { @runner.run! }
    assert_equal "blocked", channel_item["issue"]
    assert_equal "used", @coupon.reload.state
    assert_equal 1, @sent
  end

  test "same-origin follow-up is restricted, preserves list context, and never accepts success from a browser" do
    service
    approve(5000)
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    sign_in @desk
    base = { owner: @buyer.id, patient: @patient.id, completion: "failed" }
    [ {}, { owner: @buyer.id }, base ].each do |context|
      get admins_orders_path(context.merge(completion: "failed"))
      assert_select "tbody tr", text: /退款失败/, count: 1
      get admins_order_path(@row, context)
      assert_select "#service-follow-#{@number}", text: /关联前次退款单/
      assert_select "#service-refunds a", text: /退款记录/, count: 0
    end
    get admins_refund_records_path
    assert_response :forbidden
    url = refund_follow_up_admins_order_path(@row, base)
    input = { version: version, refund_no: @number }
    post url, params: input.merge(operation: "succeeded")
    assert_equal "failed", channel_item["status"]
    post url, params: input.merge(operation: "service_reapply")
    assert_redirected_to admins_order_path(@row, base.merge(anchor: "service-refund-#{@number}"))
    post url, params: input.merge(operation: "service_reapply")
    assert_equal 2, @row.reload.service_refunds.size
    assert_equal @number, @row.service_refunds.last["previous_refund_no"]
    assert_equal 0, @row.refunded
  end

  test "confirmed cash without a payer total is not guessed and the next query fills it without more benefits" do
    service
    approve(8500)
    send_once
    settle_refund(nil)
    assert_equal "cash", channel_item["issue"]
    assert_nil channel_item["payer_refund_cents"]
    assert_no_difference([ "PointOperation.count", "MembershipRecord.count", "MarketingEvent.count" ]) { settle_refund(8498) }
    assert_nil channel_item["issue"]
    assert_equal 8498, channel_item["payer_refund_cents"]
    assert_equal 1, @sent
    sign_in create_authorized_admin!(username: "cash_viewer")
    get admins_payment_records_path(q: @row.payment_no)
    assert_select ".modal", text: /累计实退现金\s*84.98/
    get admins_refund_records_path(q: @number)
    assert_select ".modal", text: /实退现金\s*84.98/
    refute_includes response.body, "核对实际服务后确认"
  end

  test "a verified failed approval cannot free another pending case or restart its clock" do
    service(completed: false)
    first = approve(4000)
    other = claim(2300)
    select_item(first)
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal [ "failed", "requested" ], @row.reload.service_refunds.pluck("status")
    assert_nil @row.fulfillment["completion_due_at"]
    proof = Review.preview(@desk, @row.id, number: other, decision: "reject")
    Review.decide!(@desk, @row.id, number: other, decision: "reject", ticket: proof.ticket, note: "已核实履约")
    assert @row.reload.fulfillment["completion_due_at"]
    assert_equal 0, @row.refunded
  end

  test "commission follows confirmed refund order when applications are reviewed last to first" do
    service(completed: false)
    first = claim(6000)
    second = claim(3500)
    approve(nil, number: second, commission: "125")
    approve(nil, number: first, pause_commission: "1")
    select_item(second)
    send_once
    settle_refund
    select_item(first)
    @reference = @reference.next
    send_once
    settle_refund
    Flow.confirm!(@a, @row.id, version: version)
    assert_equal 9500, @row.reload.refunded
    assert_equal "paused", @row.details.dig("commission", "status")
    assert_equal 20300, account.progress["amount"]
  end

  test "failure to persist the attempt sends nothing and a subsequent grant conflict only retries the grant" do
    service(discounted: true)
    approve(20000)
    audit = ->(log) { raise "audit" if log.action == "appointment.refund_sent" }
    begin
      Log.set_callback(:create, :before, audit)
      assert_raises(RuntimeError) { send_once }
      refute channel_item["attempted"]
      assert_equal 0, @sent
    ensure
      Log.skip_callback(:create, :before, audit)
    end
    @runner.run!
    conflict = ->(op) { raise Points::Pending if op.kind == "revoke" }
    begin
      PointOperation.set_callback(:create, :before, conflict)
      settle_refund
      assert_equal [ "grant" ], channel_item["follow_up"].keys
      assert_equal 1200, @buyer.reload.points
      assert_equal 0, account.progress["amount"]
    ensure
      PointOperation.skip_callback(:create, :before, conflict)
    end
    assert follow("benefits")
    assert_equal 1000, @buyer.reload.points
    assert_equal 1, PointOperation.where(kind: "return", number: @number).count
    assert_equal 1, @coupon.marketing_events.where(action: "return").count
    assert_equal 1, @sent
  end
end
