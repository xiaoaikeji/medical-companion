require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_cash"
require_relative "../support/appointment_refund"

class AppointmentRefundReviewTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentCash
  include AppointmentRefund
  include Devise::Test::IntegrationHelpers
  Review = Appointments::RefundReview
  Flow = Appointments::Cancellation
  Refund = Appointments::CancellationRefund

  setup do
    prepare_appointments
    @intake = Appointments::Intake.new(@a)
    @desk = create_authorized_admin!(username: "desk_review", role: "customer_service")
    sign_in @desk
  end

  def make(**terms)
    row = received(submit(**terms))
    Flow.request!(@b, row.id, version: row.lock_version, reason: "time")
  end

  def estimate(changes = {})
    Review.preview(@desk, @row.id, changes: changes)
  end

  def approve(ticket, **opts)
    Review.approve!(@desk, @row.id, ticket: ticket, **opts)
  end

  def original
    @row.reload.cancellation_request
  end

  def with_source
    prior = Refund.evidence_reader
    Refund.evidence_reader = ->(row) {
      { order_id: row.id, payment_no: row.payment_no, reference: "verified", party: "user", not_arrived: true,
        no_complaint: true, no_dispute: true, no_compensation: true, no_pending_gift: true, no_anomaly: true }
    }
    yield
  ensure
    Refund.evidence_reader = prior
  end

  test "preview never consumes its own reservation or writes, and approval cannot spend money or overwrite history" do
    @row = make
    before = @row.attributes.deep_dup
    quote = estimate
    assert_equal @row.paid, quote.actions["amount_cents"]
    assert_equal 0, quote.basis["reserved_cents"]
    assert_equal before, @row.reload.attributes
    assert_raises(Catalog::Error) { approve(quote.ticket, changes: { "amount_cents" => 1 }) }
    assert_raises(Catalog::Error) { approve(quote.ticket, changes: { "reject" => true }) }
    item = approve(quote.ticket)
    assert_equal "approved", item["status"]
    assert_equal quote.suggestion, original["suggestion"].except("calculated_at")
    assert_equal @desk.id, original["reviewer_id"]
    assert_equal @row.paid, original["suggested_cents"]
    assert_equal @row.paid, original.dig("suggestion", "basis", "cash", "available_cents")
    assert_equal original["reviewed_at"], original.dig("suggestion", "calculated_at")
    assert_equal [ "cancelled", "paid", "processing", 0 ], @row.values_at(:status, :payment_status, :refund_status, :refunded)
    assert_equal before["payment"], @row.payment
    assert_raises(Catalog::Error) { approve(quote.ticket) }
    assert_equal 1, Log.where(action: "appointment.refund_approved", target_id: @row.id).count
    @row.cancellation_request["amount_cents"] -= 1
    refute @row.save
  end

  test "successful prior returns reduce the ceiling and an unresolved one prevents approval" do
    row = received(submit)
    prior = { "status" => "succeeded", "amount_cents" => 9000, "refund_no" => Payments.generate_number, "payment_no" => row.payment_no }
    row.update!(refund_status: "partial", refunded: 9000, refund: { items: [ prior ] })
    @row = Flow.request!(@b, row.id, version: row.lock_version, reason: "other")
    quote = estimate
    assert_equal @row.paid - 9000, quote.basis["ceiling_cents"]
    @row.refund_items << prior.merge("status" => "unknown", "refund_no" => Payments.generate_number, "amount_cents" => 100)
    @row.save!
    assert_raises(Catalog::Error) { approve(quote.ticket) }
    assert_raises(Catalog::Error) { estimate }
    assert_equal "requested", original["status"]
  end

  test "points and coupon suggestions bind actual spend, require reprojection and a reason, never post" do
    grant_points(800)
    coupon = voucher
    @row = make(choice: "coupon", coupon_id: coupon.id, use_points: true)
    version = @row.lock_version
    before = PointOperation.count
    quote = estimate
    assert_equal 800, quote.actions["return_points"]
    assert_equal "return", quote.actions["coupon_action"]
    assert_equal 800, quote.actions["expected_points"]
    assert_raises(Catalog::Error) { estimate("return_points" => "801") }
    assert_raises(Catalog::Error) { estimate("return_points" => "-2") }
    assert_raises(Catalog::Error) { estimate("coupon_action" => "both") }
    change = { "return_points" => "500", "coupon_action" => "none" }
    assert_raises(Catalog::Error) { approve(quote.ticket, changes: change, note: "已协商") }
    adjusted = estimate(change)
    assert_equal version, @row.reload.lock_version
    assert_equal 500, adjusted.actions["expected_points"]
    assert_raises(Catalog::Error) { approve(adjusted.ticket, changes: change) }
    approve(adjusted.ticket, changes: change, note: "按原单协商结果调整权益")
    assert_equal 800, original.dig("suggestion", "actions", "return_points")
    assert_equal 500, original["credits"].values.sum
    assert_equal "none", original["coupon_action"]
    assert_equal "used", coupon.reload.state
    assert_equal before, PointOperation.count
    assert_equal 0, Points::Book.read(@buyer).available
    assert_equal 0, @row.refunded
  end

  test "a change to benefits invalidates the preview at the same order version" do
    grant_points(400)
    @row = make(use_points: true)
    quote = estimate
    grant_points(100)
    error = assert_raises(Catalog::Error) { approve(quote.ticket) }
    assert_match(/可用积分、预计积分已变化/, error.message)
    assert_equal 500, estimate.actions["expected_points"]
    assert_equal "requested", original["status"]
  end

  test "expired points await responsibility without issuing a new batch on approval" do
    Points::Ledger.new(@buyer).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex, amount: 400,
      app: @apps.first, days: 1, remark: "陪诊赠分")
    @row = make(use_points: true)
    old = estimate
    travel_to 2.days.from_now
    assert_raises(Catalog::Error) { approve(old.ticket) }
    Flow.review!(@desk, @row.id, version: @row.lock_version, party: "user", note: "已核对用户主动变更行程")
    plan = estimate
    assert_equal 7, plan.basis.dig("points", "expired_point_days")
    assert_equal 400, plan.actions["credited_points"]
    assert_no_difference("PointOperation.count") { approve(plan.ticket) }
    assert_equal 0, Points::Book.read(@buyer).available
  end

  test "unsupported claims in a prior refund do not duplicate a benefit return" do
    grant_points(800)
    row = received(submit(choice: "coupon", coupon_id: voucher.id, use_points: true))
    prior = { "status" => "succeeded", "refund_no" => Payments.generate_number, "payment_no" => row.payment_no,
      "amount_cents" => 1000, "return_points" => 200 }
    row.update!(refund_status: "partial", refunded: 1000, refund: { items: [ prior ] })
    @row = Flow.request!(@b, row.id, version: row.lock_version, reason: "other")
    assert_raises(Catalog::Error) { estimate }
    @row.refund_items.first.merge!("return_points" => 0, "coupon_action" => "return")
    @row.save!
    assert_raises(Catalog::Error) { estimate }
    assert_equal "requested", original["status"]
  end

  test "expired coupon requires responsibility and reserves only the original without issuing" do
    coupon = voucher
    @row = make(choice: "coupon", coupon_id: coupon.id)
    before = estimate
    travel_to coupon.reload.expires_at, with_usec: true
    assert_raises(Catalog::Error) { approve(before.ticket) }
    Flow.review!(@desk, @row.id, version: @row.lock_version, party: "platform", note: "平台未能履约")
    quote = estimate
    assert_equal "reissue", quote.actions["coupon_action"]
    assert_raises(Catalog::Error) { estimate("coupon_action" => "return") }
    approve(quote.ticket)
    assert_equal "used", coupon.reload.state
    assert_empty Coupon.where(replacement_for: coupon)
  end

  test "stale, wrong reviewer and narrowed or revoked access cannot sign" do
    @row = make
    quote = estimate
    other = create_authorized_admin!(username: "other_review", role: "operator")
    assert_raises(Catalog::Error) { Review.approve!(other, @row.id, ticket: quote.ticket) }
    @row.touch
    assert_raises(Catalog::Error) { approve(quote.ticket) }
    settings = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    settings.update!(settings: settings.settings.merge("app_ids" => [ @apps.last.id ]))
    assert_raises(ActiveRecord::RecordNotFound) { estimate }
    assert_raises(ActiveRecord::RecordNotFound) { approve(quote.ticket) }
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { approve(quote.ticket) }
    assert_equal "requested", original["status"]
  end

  test "unmatched receipt or open complaints block without deductions" do
    @row = make
    quote = estimate
    @row.update!(details: @row.details.merge("complaints" => [ { "submitted_at" => Time.current.iso8601 } ]))
    assert_raises(Catalog::Error) { estimate }
    @row.update!(details: @row.details.except("complaints"), payment: @row.payment.merge("issue" => "conflict"))
    assert_raises(Catalog::Error) { approve(quote.ticket) }
    assert_raises(Catalog::Error) { estimate }
    assert_equal "requested", original["status"]
  end

  test "three scopes retain context, approval links finance and personal logs without forwarding the reason" do
    grant_points(800)
    @row = make(use_points: true, choice: "coupon", coupon_id: voucher.id)
    base = { owner: @buyer.id, patient: @patient.id, cancellation: "requested" }
    [ {}, { owner: @buyer.id }, base ].each do |context|
      get admins_orders_path(context.merge(cancellation: "requested"))
      assert_select "tbody tr", count: 1, text: /退款待审核/
      get admins_order_path(@row, context)
      assert_response :success
      assert_select "#refund-review form"
      assert_select "#refund-review .bg-gray-50", text: /其他申请占用/
      assert_select "#refund-review [data-panel], #refund-review [data-suggestion]", count: 0
      assert_select "#refund-review [data-enhanced-select=single]"
      assert_select "#refund-review [name='refund[amount_cents]']", count: 0
      assert_select "#cancellation a", text: /退款记录/, count: 0
    end
    url = refund_review_admins_order_path(@row, base)
    ticket = css_select("#refund-review input[name='refund[ticket]']").first["value"]
    post url, params: { refund: { ticket: ticket, amount_cents: 100 } }
    assert_response :bad_request
    edit = { return_points: "400", coupon_action: "none", review_note: "已核对协商意见" }
    post url, params: { refund: edit.merge(ticket: ticket) }
    assert_response :unprocessable_content
    assert_select "#refund-review[data-reopen]", text: /核对最新试算/
    assert_equal "requested", original["status"]
    post url, params: { refund: edit, recalculate: "1" }
    assert_response :success
    assert_select "#refund-review[data-reopen]", text: /预计 400 分/
    current = css_select("#refund-review input[name='refund[ticket]']").first["value"]
    post url, params: { refund: edit.merge(ticket: current) }
    assert_redirected_to admins_order_path(@row, base.merge(anchor: "cancellation"))
    follow_redirect!
    assert_select "#refund-review", count: 0
    assert_select "#refund-approval", text: /调整后核准/
    assert_select "#refund-approval", text: /已核对协商意见/
    refute_includes @row.reload.refund.to_json, edit[:review_note]
    @row.cancellation_request["refund_no"] = Payments.generate_number
    assert_equal "核准理由待核实", Review.note_for(@row)
    get admins_orders_path(base)
    assert_select "tbody tr", count: 0
    get admins_orders_path(base.merge(cancellation: "approved"))
    assert_select "tbody tr", count: 1, text: /已核准待出款/
    log = Log.find_by!(target_id: @row.id, action: "appointment.refund_approved")
    get admins_operation_log_path(log)
    assert_select "a[href=?]", admins_order_path(@row, anchor: "cancellation")
    refute_includes response.body, edit[:review_note]
    get admins_refund_records_path
    assert_response :forbidden
    sign_in create_authorized_admin!(username: "operator_refunds", role: "operator")
    get admins_refund_records_path(status: "approved")
    assert_select ".modal", text: /核准金额/
    refute_includes response.body, edit[:review_note]
    assert_select ".modal", text: /实退现金\s*—/
    assert_select ".modal a[href=?]", admins_order_path(@row, anchor: "cancellation")
  end

  test "an audit failure reverts the whole approval" do
    @row = make
    quote = estimate
    callback = ->(log) { raise "audit" if log.action == "appointment.refund_approved" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { approve(quote.ticket) }
    assert_equal "requested", original["status"]
    assert_nil original["approval"]
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "automation independently rechecks eligibility, saves once and never transfers" do
    with_source do
      @row = make
      assert_equal "auto_service", original["decision"]
      2.times { assert_empty Review.sweep }
      assert_equal "approved", original["status"]
      assert_equal "auto_service", original.dig("approval", "method")
      assert_equal :auto_service, Refund.recheck!(@row.id, original["refund_no"])
      assert_equal 0, @row.refunded
      assert_equal 1, Log.where(action: "appointment.refund_approved", target_id: @row.id).count
    end
  end

  test "approved automation is paused without rewriting its plan after evidence is lost" do
    @row = with_source { make }
    with_source { Review.automatic!(@row.id) }
    saved = original.deep_dup
    assert_equal :manual, Refund.recheck!(@row.id, saved["refund_no"])
    assert_equal saved, original
  end

  test "declined replacement and independent compensation retain the entire payment" do
    @row = make
    @row.cancellation["reason"] = "declined"
    @row.details["unfulfilled"]["reason"] = "declined"
    @row.details["change"] = { "state" => "refund", "responsibility" => "declined" }
    @row.cancellation_request["reason"] = "declined"
    @row.details["compensations"] = [ { "status" => "submitted" } ]
    @row.save!
    quote = estimate
    assert_match(/已有补偿/, quote.basis["compensation"])
    assert_equal @row.paid, approve(quote.ticket)["amount_cents"]
  end

  test "wrong origin, accidental start and self-assignment are not ordinary cancellations" do
    @row = make
    @row.cancellation["taker_user_id"] = @buyer.id
    @row.save!
    assert_raises(Catalog::Error) { estimate }
    @row.cancellation.delete("taker_user_id")
    @row.details["fulfillment"] = { "started_at" => Time.current.iso8601 }
    @row.update_columns(details: @row.details)
    assert_raises(Catalog::Error) { estimate }
    @row.details.delete("fulfillment")
    @row.update_columns(details: @row.details, payment: @row.payment.merge("identity_id" => UserApp.find_by!(user: @other).id))
    assert_raises(Catalog::Error) { estimate }
    assert_equal "requested", original["status"]
  end

  test "automation never approves a request when external facts disappear" do
    @row = with_source { make }
    assert_empty Review.sweep
    assert_equal [ "manual", "requested" ], original.values_at("decision", "status")
    with_source { assert_nil Review.automatic!(@row.id) }
  end
end
