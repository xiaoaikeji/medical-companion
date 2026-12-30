require "test_helper"
require_relative "../support/receipt_task_checks"
require_relative "../support/appointment_refund_channel"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_cash"
require_relative "../support/wechat_http_test"
require_relative "../support/wechat_pay_protocol"

class AppointmentRefundExecutionTest < ActionDispatch::IntegrationTest
  include ReceiptTaskChecks
  include AppointmentRefundChannel
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentCash
  include WechatHttpTest
  include WechatPayProtocol
  include Devise::Test::IntegrationHelpers

  Review = Appointments::RefundReview
  Execution = Appointments::RefundExecution

  test "configured refund sends one approved appointment refund execution then only queries the original" do
    prepare
    verify_configured_refund
  end

  setup do
    install_wechat_stubs
    prepare_appointments
    @mini_program = @apps.first
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @identity.update!(last_sign_in_at: Time.current)
    @pay = Appointments::Payment.new(@a)
    @intake = Appointments::Intake.new(@a)
    @desk = create_authorized_admin!(username: "refund_help", role: "customer_service")
    @transaction = "420000000000000000001"
    @service.update!(price: 29800)
    @values[:service_version] = @service.lock_version
    @sent = 0
    @reference = "500000000000000000001"
  end

  teardown { remove_wechat_stubs }

  def prepare(version = "v3", prior: false, changes: {}, **terms)
    @version = version
    @row = submit(**terms)
    start(@row, version)
    notify(@row, data(@row))
    assert_response :success
    @row.reload
    if prior
      @row.update!(refund_status: "partial", refunded: 9000, refund: { items: [
        { status: "succeeded", amount_cents: 9000, payer_refund_cents: 9000, payment_no: @row.payment_no, refund_no: Payments.generate_number }
      ] })
    end
    @row = Appointments::Cancellation.request!(@b, @row.id, version: @row.lock_version, reason: "time")
    approve(changes)
  end

  def approve(changes = {})
    quote = Review.preview(@desk, @row.id, changes: changes)
    item = Review.approve!(@desk, @row.id, ticket: quote.ticket, changes: changes, note: "已核实本单退款方案")
    @number, @amount = item.values_at("refund_no", "amount_cents")
    @runner = Execution.new(@row.id, refund_no: @number, http: HttpConnection)
  end

  def current = @row.reload.cancellation_request

  alias channel_item current

  def follow(action)
    Execution.follow_up!(@desk, @row.id, version: @row.reload.lock_version, refund_no: @number, action: action)
  end

  %w[v2 v3].each do |version|
    test "#{version} credits the remaining 208 once, separates cash, rejects conflicts and keeps the prior refund" do
      prepare(version, prior: true)
      assert_equal 20800, @amount
      send_once
      assert_equal "processing", current["status"]
      assert_equal 9000, @row.refunded
      lookup { receipt("SUCCESS", cash: 20790, query: true) }
      @runner.run!
      assert_equal "succeeded", current["status"]
      assert_equal [ 29800, "full" ], @row.values_at(:refunded, :refund_status)
      assert_equal 20790, current["payer_refund_cents"]
      before = current.deep_dup
      notice(receipt("SUCCESS", cash: 20790))
      assert_response :success
      assert_equal before, current
      notice(receipt("SUCCESS", cash: 20791))
      assert_response :bad_request
      assert_equal 20790, current["payer_refund_cents"]
      assert_equal 1, @sent
      sign_in create_authorized_admin!(username: "cash_check")
      get admins_payment_records_path(q: @row.payment_no)
      assert_select ".modal", text: /取消后退款\s*已退款/
      get admins_order_path(@row)
      assert_select "#cancellation", text: /此前已退\s*90 元/
      assert_select "#cancellation", text: /累计实退现金\s*297.9/
    end
  end

  test "a synchronous success is only acceptance, unsigned and wrong-amount notices cannot post" do
    prepare
    send_once { receipt("SUCCESS") }
    assert_equal "processing", current["status"]
    notice(receipt("SUCCESS"), bad: true)
    assert_response :bad_request
    payload = receipt("SUCCESS")
    payload["amount"]["refund"] -= 1
    notice(payload)
    assert_response :bad_request
    assert_equal "mismatch", current["issue"]
    assert_nil @row.payment["issue"]
    assert_equal 0, @row.refunded
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    notice(receipt("ABNORMAL"))
    assert_response :success
    assert_equal "succeeded", current["status"]
    assert_equal @amount, @row.refunded
    assert_equal 1, Log.where(target_id: @row.id, action: "appointment.refund_succeeded").count
  end

  test "desk follows the charge through an unresolved check and withdraws access on a scope change" do
    @row = submit
    start(@row)
    state = "USERPAYING"
    stub_query(@row) { state == "offline" ? raise(Faraday::TimeoutError) : data(@row, state: state) }
    @pay.query!(@row.id)
    assert_receipt_progress
    state = "offline"
    assert_raises(Payments::Unavailable) { @pay.query!(@row.id) }
    assert_receipt_progress "query"
    snapshot = @row.reload.attributes
    link = check_receipt_link("collections", "service", @row.payment_no, "amount")
    assert_equal snapshot, @row.reload.attributes
    other = @apps.find { |app| app.id != @row.app_id }
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    previous = grant.settings.deep_dup
    grant.update!(settings: previous.merge("app_ids" => [ other.id ]))
    assert_receipt_progress
    get link
    assert_response :not_found
    grant.update!(settings: previous)
    state = "NOTPAY"
    @pay.query!(@row.id)
    assert_receipt_progress
  end

  test "first submission times out, missing and abnormal results retain the reservation, later query posts without sending" do
    prepare
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    assert_equal "unknown", current["issue"]
    assert_raises(Catalog::Error) { follow("reapply") }
    assert_receipt_progress "unknown"
    check_receipt_link("refunds", "cancellation", @number, "cancellation")
    lookup { receipt("ABNORMAL") }
    @runner.run!
    assert_equal "abnormal", current["issue"]
    lookup { receipt("PROCESSING") }
    @runner.run!
    assert_equal "abnormal", current["issue"]
    assert_equal "processing", @row.refund_status
    assert_receipt_progress "verify"
    lookup { receipt("SUCCESS") }
    @runner.run!
    assert_nil current["payer_refund_cents"]
    assert_equal "cash", current["issue"]
    lookup { receipt("SUCCESS", cash: 0) }
    @runner.run!
    assert_equal 0, current["payer_refund_cents"]
    assert_nil current["issue"]
    assert_receipt_progress
    assert_equal 1, @sent
  end

  test "closed does not erase an earlier success and permits one linked manual reapplication" do
    prepare(prior: true)
    send_once
    notice(receipt("CLOSED", cash: 0))
    assert_response :success
    assert_equal "failed", current["status"]
    assert_equal [ 9000, "partial" ], @row.values_at(:refunded, :refund_status)
    assert_receipt_progress "reapply"
    follow("reapply")
    assert_equal @number, current["previous_refund_no"]
    refute_equal @number, current["refund_no"]
    assert_equal "manual", current["decision"]
    assert_raises(Catalog::Error) { follow("reapply") }
    assert_receipt_progress
    assert_equal 1, receipt_tasks.summary["aftercare"]
    notice(receipt("CLOSED", cash: 0))
    assert_response :success
    assert_equal "requested", current["status"]
    approve
    assert_equal 20800, @amount
    assert_equal 3, @row.reload.refund_items.size
  end

  test "approved points are independent of a conflicting voucher and retry never duplicates a credit" do
    grant_points(800)
    coupon = voucher
    prepare(use_points: true, choice: "coupon", coupon_id: coupon.id, changes: { "return_points" => "500" })
    send_once
    coupon.reload.update!(order_number: "different")
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal [ "coupon" ], current["follow_up"].keys
    assert_equal 500, @buyer.reload.points
    assert_equal 27000, @row.refunded
    assert_not follow("benefits")
    assert_receipt_progress "restore"
    coupon.update!(order_number: @row.order_no)
    assert follow("benefits")
    assert_equal "available", coupon.reload.state
    assert_equal 1, PointOperation.where(kind: "return", number: @number).count
    assert_empty current["follow_up"]
    assert_raises(Catalog::Error) { follow("benefits") }
    assert_receipt_progress
    @runner.run!
    assert_equal 1, @sent
  end

  test "only approved replacement issues a single copy rather than unlocking the original" do
    coupon = voucher
    prepare(choice: "coupon", coupon_id: coupon.id, changes: { "coupon_action" => "reissue" })
    send_once
    2.times { notice(receipt("SUCCESS", cash: @amount)) }
    assert_response :success
    assert_empty current["follow_up"]
    assert_equal "replaced", coupon.reload.state
    copy = Coupon.where(replacement_for: coupon).sole
    assert_equal copy.snapshot, coupon.snapshot
    assert_equal copy.id, current["replacement_coupon_id"]
  end

  test "failure writing the cash audit rolls cash and benefits back and query alone recovers" do
    grant_points(400)
    coupon = voucher
    prepare(use_points: true, choice: "coupon", coupon_id: coupon.id)
    send_once
    callback = ->(log) { raise "audit" if log.action == "appointment.refund_succeeded" }
    begin
      Log.set_callback(:create, :before, callback)
      lookup { receipt("SUCCESS", cash: @amount) }
      assert_raises(RuntimeError) { @runner.run! }
      assert_equal "processing", current["status"]
      assert_equal 0, @row.refunded
      assert_equal 0, @buyer.reload.points
      assert_equal "used", coupon.reload.state
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    @runner.run!
    assert_equal "succeeded", current["status"]
    assert_equal @amount, @row.refunded
    assert_equal 400, @buyer.reload.points
    assert_equal "available", coupon.reload.state
    assert_equal 1, @sent
  end

  test "a different application, merchant, original, currency, or receipt cannot settle even with a signature" do
    prepare
    send_once
    [ { "appid" => @apps.last.appid }, { "out_trade_no" => Payments.generate_number },
      { "transaction_id" => "314159" }, { "out_refund_no" => Payments.generate_number },
      { "refund_id" => "314159" }, { "mchid" => "110" },
      { "amount" => { "total" => @row.paid, "refund" => @amount, "currency" => "USD" } } ].each do |bad|
      lookup { receipt("SUCCESS").merge(bad) }
      assert_raises(Payments::InvalidResult) { @runner.run! }
      assert_equal "processing", current["status"]
      assert_equal 0, @row.refunded
    end
    assert_equal 1, @sent
  end

  test "a provider reference already recorded against a different order cannot be credited" do
    prepare
    other = submit(key: "separate")
    other.update!(payment_no: Payments.generate_number, payment: @row.payment.except("transaction_no", "paid_at", "paid_cents"),
      refund: { items: [ { refund_no: Payments.generate_number, channel_refund_no: @reference } ] })
    assert_raises(Payments::InvalidResult) { send_once }
    assert_equal "mismatch", current["issue"]
    assert_equal 0, @row.refunded
    assert_nil current["channel_refund_no"]
    assert_raises(Catalog::Error) { follow("reapply") }
  end

  test "failed signoff audit prevents the wire request and disabled reviewer blocks a previously approved order" do
    prepare
    callback = ->(log) { raise "audit" if log.action == "appointment.refund_sent" }
    begin
      Log.set_callback(:create, :before, callback)
      assert_raises(RuntimeError) { send_once }
      refute current["attempted"]
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_equal 0, @sent
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { @runner.run! }
    assert_equal "blocked", current["issue"]
    @desk.update!(enabled: true)
    assert_receipt_progress "blocked"
    @runner.run!
    assert_receipt_progress
    assert_equal 1, @sent
  end

  test "only a confirmed close permits reapplication and a late conflicting receipt blocks the successor" do
    prepare
    send_once
    notice(receipt("CLOSED", cash: 120))
    assert_response :bad_request
    assert_raises(Catalog::Error) { follow("reapply") }
    notice(receipt("CLOSED", cash: 0))
    assert_response :success
    follow("reapply")
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :bad_request
    assert_equal "requested", current["status"]
    assert_equal "mismatch", @row.refund_items.first["issue"]
    assert_receipt_progress "verify"
    check_receipt_link("refunds", "cancellation", @number, "cancel-refund-#{@number}")
    assert_raises(Catalog::Error) { Review.preview(@desk, @row.id) }
    assert_equal 0, @row.refunded
  end

  test "scope, navigation and original receipt restrict who can reopen a failed request" do
    prepare
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    sign_in @desk
    base = { owner: @buyer.id, patient: @patient.id, cancellation: "failed" }
    [ {}, { owner: @buyer.id }, base ].each do |context|
      get admins_orders_path(context.merge(cancellation: "failed"))
      assert_select "tbody tr", text: /退款失败/, count: 1
      get admins_order_path(@row, context)
      assert_select "#refund-follow-up", text: /原退款已终止/
      assert_select "#refund-history", text: /退款失败/
      assert_select "#cancellation.gap-3 > section.card", count: 3
      assert_select "#cancellation > #refund-approval.card > .card-header", text: /退款核准记录/
      assert_select "#cancellation > .card > details#refund-history.card-body > summary", text: /退款办理记录/
      assert_select "#refund-follow-up .modal-dialog-scrollable"
      assert_select "#cancellation > .card > .card-body dt", text: "结果核实时间", count: 1
      assert_select "#cancellation [data-field-group='退款结果'] dt", text: "结果核实时间"
      assert_select "#cancellation > .card > .card-header > .d-flex.flex-wrap.gap-2 > [data-bs-target='#refund-follow-up']"
      assert_select "#cancellation a", text: /查看退款记录/, count: 0
    end
    get admins_refund_records_path
    assert_response :forbidden
    current
    url = refund_follow_up_admins_order_path(@row, base)
    fields = { version: @row.lock_version, refund_no: @number }
    post url, params: fields.merge(operation: "succeeded")
    assert_equal "failed", current["status"]
    post url, params: fields.merge(operation: "reapply")
    assert_redirected_to admins_order_path(@row, base.merge(anchor: "cancellation"))
    follow_redirect!
    assert_select "#refund-review"
    assert_select "#refund-history", text: /已核实本单退款方案/
    post url, params: fields.merge(operation: "reapply")
    assert_equal 2, @row.reload.refund_items.size
    get admins_orders_path(base)
    assert_select "tbody tr", count: 0
    get admins_order_path(@row, owner: @other.id)
    assert_response :not_found
    sign_in create_authorized_admin!(username: "refund_finance", role: "operator")
    get admins_refund_records_path(q: @reference)
    assert_select ".modal", text: /原渠道已终止/
    refute_includes response.body, "已核实本单退款方案"
  end

  test "only unmatched benefits remain actionable; an expired voucher is not revived" do
    voucher = self.voucher
    prepare(choice: "coupon", coupon_id: voucher.id)
    send_once
    travel_to voucher.expires_at + 1.second
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal [ "coupon" ], current["follow_up"].keys
    sign_in @desk
    get admins_orders_path(cancellation: "restore")
    assert_select "tbody tr", text: /权益待处理/
    get admins_order_path(@row)
    assert_select "#refund-follow-up", text: /复查未完成项/
    post refund_follow_up_admins_order_path(@row), params: { operation: "benefits", version: @row.lock_version, refund_no: @number }
    assert_redirected_to admins_order_path(@row, anchor: "cancellation")
    assert_equal "used", voucher.reload.state
    assert_equal "succeeded", current["status"]
    assert_equal 1, @sent
    sign_in create_authorized_admin!(username: "refund_cash", role: "operator")
    get admins_refund_records_path(status: "restore")
    assert_select "tbody tr", text: /权益待处理/
    assert_select ".modal", text: /有差异/
  end

  test "automatic approval cannot run after the independent evidence source disappears" do
    refunds = Appointments::CancellationRefund
    original = refunds.evidence_reader
    refunds.evidence_reader = ->(row) {
      { order_id: row.id, payment_no: row.payment_no, reference: "verified", party: "user", not_arrived: true,
        no_complaint: true, no_compensation: true, no_pending_gift: true, no_anomaly: true, no_dispute: true }
    }
    @row = submit
    start(@row)
    notify(@row, data(@row))
    @row = Appointments::Cancellation.request!(@b, @row.id, version: @row.reload.lock_version, reason: "time")
    approved = Review.automatic!(@row.id)
    assert_equal "auto_service", approved["decision"]
    refunds.evidence_reader = nil
    runner = Execution.new(@row.id, refund_no: approved["refund_no"], http: HttpConnection)
    assert_raises(Catalog::Error) { runner.run! }
    assert_equal "blocked", current["issue"]
    assert_equal approved["approval"], current["approval"]
    refute current["attempted"]
  ensure
    refunds.evidence_reader = original
  end

  test "cash success with conflicting points leaves voucher intact and only missing credit can be retried" do
    grant_points(800)
    coupon = voucher
    prepare(use_points: true, choice: "coupon", coupon_id: coupon.id)
    send_once
    callback = ->(operation) { raise Points::Mismatch if operation.kind == "return" }
    begin
      PointOperation.set_callback(:create, :before, callback)
      notice(receipt("SUCCESS", cash: @amount))
      assert_response :success
      assert_equal [ "points" ], current["follow_up"].keys
      assert_equal 0, @buyer.reload.points
      assert_equal "available", coupon.reload.state
      assert_equal @amount, @row.refunded
    ensure
      PointOperation.skip_callback(:create, :before, callback)
    end
    assert follow("benefits")
    assert_equal 800, @buyer.reload.points
    assert_equal 1, MarketingEvent.where(coupon: coupon, action: "return").count
    assert_equal 1, @sent
  end

  test "revocation, new dispute and another reservation stop execution before a channel call" do
    prepare
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { @runner.run! }
    @desk.update!(enabled: true)
    @row.reload.update!(details: @row.details.merge("risks" => [ { "status" => "pending" } ]))
    assert_raises(Catalog::Error) { @runner.run! }
    @row.details.delete("risks")
    @row.refund_items << { "refund_no" => Payments.generate_number, "status" => "unknown", "amount_cents" => 10, "payment_no" => @row.payment_no }
    @row.save!
    assert_raises(Catalog::Error) { @runner.run! }
    refute current["attempted"]
  end
end
