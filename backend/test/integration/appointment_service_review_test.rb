require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class AppointmentServiceReviewTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Review = Appointments::ServiceRefundReview
  Refund = Appointments::ServiceRefund
  Flow = Appointments::Completion
  NOTE = "经双方核实改期项目的费用"

  setup { Setting.create!(key: "commission", settings: { rate_bps: 8000, settle_days: 3 }) }

  test "cash ceiling after a previous success, immutable application and approval, no execution or ledger change" do
    complete
    previous(9000, "succeeded")
    claim(24999)
    quote = estimate
    assert_equal 20800, quote.actions["amount_cents"]
    closing = @row.reload.completed_at
    due = @row.fulfillment["review_due_at"]
    original = @row.service_refunds.last.deep_dup
    assert_no_difference([ "PointOperation.count", "MembershipRecord.count", "MarketingEvent.count" ]) do
      decide(quote)
    end
    approved = @row.reload.service_refunds.sole
    assert_equal [ "approved", 24999, 20800 ], approved.values_at("status", "requested_cents", "amount_cents")
    assert_equal original["reason"], approved["reason"]
    assert_equal original["suggestion"], approved["suggestion"]
    assert_equal [ 9000, closing, due ], [ @row.refunded, @row.completed_at, @row.fulfillment["review_due_at"] ]
    assert_equal "approved", Refund.history(@b, @row.id).sole["status"]
    assert_raises(Catalog::Error) { decide(quote) }
    assert_raises(Catalog::Error) { Appointments::RefundReview.preview(@desk, @row.id) }
    assert_raises(Payments::InvalidResult) { Appointments::RefundReceipt.new(@row, @number) }
    assert_equal 1, Log.where(action: "appointment.service_approved", target_id: @row.id).count
    approved["approval"]["actions"]["amount_cents"] = 1
    refute @row.save
  end

  %w[unknown processing].each do |status|
    test "#{status} blocks a later decision under the lock until the prior result and a new preview" do
      complete(confirm: false)
      previous(9000, status)
      claim(9800)
      held = estimate
      assert_equal 20800, held.basis.dig("cash", "ceiling_cents")
      assert_match(/前笔/, assert_raises(Catalog::Error) { decide(held) }.message)
      assert_equal "requested", @row.reload.service_refunds.sole["status"]
      @row.refund_items.first["status"] = "succeeded"
      @row.update!(refunded: 9000)
      assert_raises(Catalog::Error) { decide(held) }
      decide(estimate)
      assert_equal 9800, @row.reload.service_refunds.sole.dig("approval", "actions", "amount_cents")
      assert_equal 9000, @row.refunded
    end
  end

  test "two ordinary requests, adjusting each cash amount replaces only its own hold" do
    complete
    first = claim(6000)
    last = claim(3500)
    other = estimate
    @number = first
    assert_equal 26300, estimate.basis.dig("cash", "ceiling_cents")
    %w[0 -10 263.01 4e1 23.009].each { |v| assert_raises(Catalog::Error) { estimate("amount" => v) } }
    changes = { "amount" => "41.01" }
    q = estimate(changes)
    assert_raises(Catalog::Error) { decide(q, changes: changes) }
    decide(q, changes: changes, note: NOTE)
    @number = last
    assert_raises(Catalog::Error) { decide(other) }
    assert_equal 25699, estimate.basis.dig("cash", "ceiling_cents")
    decide(estimate)
    assert_equal [ 4101, 3500 ], @row.reload.service_refunds.pluck("amount_cents")
    assert_equal [ 6000, 3500 ], @row.service_refunds.pluck("applied_cents")
    assert_equal NOTE, Appointments::RefundReview.note_for(@row, @row.service_refunds.first)
    refute_includes @row.refund.to_json, NOTE
    refute_includes Log.where(action: "appointment.service_approved").pluck(:details).to_json, NOTE
  end

  test "a missing requested amount requires a positive explicit amount and a single reason" do
    complete(confirm: false)
    claim
    assert_nil estimate.actions["amount_cents"]
    assert_raises(Catalog::Error) { decide(estimate) }
    edits = { "amount" => "85.37" }
    assert_raises(Catalog::Error) { decide(estimate, changes: edits, note: NOTE) }
    q = estimate(edits)
    assert_raises(Catalog::Error) { decide(q, changes: edits) }
    decide(q, changes: edits, note: NOTE)
    assert_nil @row.reload.service_refunds.sole["requested_cents"]
    assert_equal 8537, @row.service_refunds.sole["amount_cents"]
    assert_equal 21263, Refund.preview(@b, @row.id)["ceiling_cents"]
    assert_equal "pending_completion", @row.status
    assert_nil @row.fulfillment["completion_due_at"]
  end

  test "rejection preserves an independent blocker, first clock and other requests" do
    complete(confirm: false)
    travel 2.hours
    first = claim(6000)
    claim(3500)
    reject
    assert_equal "processing", @row.reload.refund_status
    assert_equal 23800, Refund.preview(@a, @row.id)["ceiling_cents"]
    @number = first
    stale = reject_quote
    @row.update!(details: @row.details.merge("complaints" => [ { "submitted_at" => Time.current.iso8601 } ]))
    assert_raises(Catalog::Error) { decide(stale, decision: "reject", note: NOTE) }
    assert_raises(Catalog::Error) { decide(reject_quote, decision: "reject") }
    reject
    assert_equal "none", @row.reload.refund_status
    assert_equal [ "complaints" ], @row.fulfillment["completion_blocks"]
    assert_equal 22.hours.to_i, @row.fulfillment["completion_remaining_seconds"]
    travel 1.day
    @row.update!(details: @row.details.except("complaints"))
    Flow.recheck!(@row.id)
    assert_equal (Time.current + 22.hours).iso8601(6), @row.reload.fulfillment["completion_due_at"]
  end

  test "a partial finding is net of the other hold and its initial commission is not scaled" do
    serving(cash: true)
    travel 2.hours
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "检查未能安排") }
    Flow.handle!(@desk, @row.id, version: version, decision: "partial", checks: %w[parties service],
      note: NOTE, refund: "125", commission: "120")
    first = claim(3000)
    claim
    before = estimate
    assert_equal 9500, before.actions["amount_cents"]
    assert_equal 12000, before.basis.dig("commission", "original")
    assert_equal 12500, before.basis.dig("interruption", "refund_target")
    decide(before)
    @number = first
    decide(estimate)
    assert_equal [ 3000, 9500 ], @row.reload.service_refunds.pluck("amount_cents")
    assert_equal 3000, @row.service_refunds.first.dig("review", "cash", "reference_cents")
    assert_equal 12000, @row.details.dig("commission", "cents")
    assert_equal "pending", @row.details.dig("benefits", "state")
  end

  test "redeemed points, original coupon, net grant, progress and agreed commission are only projected" do
    discounts
    claim(20000)
    full = { "party" => "platform" }
    expected = estimate(full)
    assert_equal [ 1000, 200, "return", 19200 ], expected.actions.values_at("return_points", "revoke_points", "coupon_action", "commission_cents")
    assert_equal 0, expected.basis.dig("level", "after", "amount")
    part = full.merge("amount" => "50")
    proposal = estimate(part)
    assert_equal [ 0, 50, "none", 19200 ], proposal.actions.values_at("return_points", "revoke_points", "coupon_action", "commission_cents")
    assert_equal 15000, proposal.basis.dig("level", "after", "amount")
    assert_raises(Catalog::Error) { estimate(part.merge("commission" => "193")) }
    assert_raises(Catalog::Error) { estimate(part.merge("revoke_points" => "201")) }
    custom = part.merge("return_points" => "550", "coupon_action" => "return", "revoke_points" => "35", "commission" => "150")
    q = estimate(custom)
    assert_equal 15, q.actions["waived_points"]
    before = @buyer.reload.points
    assert_no_difference([ "MembershipRecord.count", "PointOperation.count", "Coupon.count" ]) { decide(q, changes: custom, note: NOTE) }
    assert_equal "used", @coupon.reload.state
    assert_equal before, @buyer.reload.points
    claim(15000)
    other = estimate
    # The first plan is reserved, not settled. Its 550 points are
    # unavailable but the current payment has not yet been refunded in full.
    assert_equal 450, other.basis.dig("points", "remaining")
    assert_equal [ 0, 150, "none" ], other.actions.values_at("return_points", "revoke_points", "coupon_action")
    assert_raises(Catalog::Error) { estimate("return_points" => "451") }
    assert_raises(Catalog::Error) { estimate("coupon_action" => "reissue") }
    assert_raises(Catalog::Error) { estimate("commission" => "140") }
  end

  test "expired voucher requires evidence and a changed ledger invalidates an old decision" do
    discounts
    claim(20000)
    travel_to @coupon.expires_at, with_usec: true
    quote = estimate
    assert quote.basis["blocked"]
    assert_raises(Catalog::Error) { decide(quote) }
    changes = { "party" => "platform" }
    fresh = estimate(changes)
    assert_equal "reissue", fresh.actions["coupon_action"]
    grant_points(50)
    assert_raises(Catalog::Error) { decide(fresh, changes: changes) }
    assert_raises(Catalog::Error) { estimate(changes.merge("coupon_action" => "return")) }
    decide(estimate(changes), changes: changes)
    assert_empty Coupon.where(replacement_for: @coupon)
  end

  test "permission, actor and payment evidence rechecked before committing or rejecting" do
    complete
    claim(6100)
    q = estimate
    other = create_authorized_admin!(username: "other_staff", role: "operator")
    assert_raises(Catalog::Error) { Review.decide!(other, @row.id, number: @number, ticket: q.ticket) }
    assert_raises(Catalog::Error) { Review.preview(@desk, @row.id, number: Payments.generate_number) }
    assert_raises(Catalog::Error) { estimate("level" => "unknown") }
    assert_raises(Catalog::Error) { decide(q, decision: "reject", note: NOTE) }
    setting = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    setting.update!(settings: setting.settings.merge("app_ids" => [ @apps.last.id ]))
    assert_raises(Patients::Denied) { decide(q) }
    @row.reload.update!(payment: @row.payment.merge("issue" => "cash"))
    assert_raises(Catalog::Error) { Review.preview(other, @row.id, number: @number) }
  end

  test "audit failure rolls back rejection, released hold and clock" do
    complete(confirm: false)
    claim
    q = reject_quote
    before = @row.reload.attributes
    callback = ->(log) { raise "audit" if log.action == "appointment.service_rejected" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { decide(q, decision: "reject", note: NOTE) }
    assert_equal before, @row.reload.attributes
    assert_not Log.exists?(target_id: @row.id, action: "appointment.completion_resumed")
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "the request is a warning threshold, while the live payment ceiling still blocks approval" do
    complete
    previous(9000, "succeeded")
    claim(10000)
    sign_in @desk
    get admins_order_path(@row, review_number: @number, review_decision: "approve")
    assert_select "#service_review_amount[data-requested-cents='10000'][data-ceiling-cents='20800']"
    assert_select "#service-review [data-over-request]", count: 0
    assert_select "#service-review header.modal-header:not([class*='px-']) > button.btn-close[type=button][data-bs-dismiss=modal][aria-label='关闭']", count: 1
    assert_select "#service-review .form-hint button[data-suggestion='100']"
    assert_select "#service-review [data-panel='1'] .bg-gray-50 .text-primary", count: 1
    assert_select "#service-review [data-panel='1'] #service_review_party[data-enhanced-select=single]"
    assert_select "#service-review [data-panel='1'] [aria-label='查看责任归属说明'][title*='佣金结算']"
    assert_select "#service-review [data-panel='3'] aside", text: /原单与申请/

    url = service_review_admins_order_path(@row)
    edits = { number: @number, decision: "approve", amount: "120", review_note: NOTE }
    post url, params: { service_review: edits.merge(amount: "210"), recalculate: "1" }
    assert_response :unprocessable_content
    assert_select "#service-review [data-review-error][hidden]"
    assert_select "#service_review_amount[value='210'][data-ceiling-cents='20800']"
    assert_select "#service-review [data-admin-submit][disabled]"
    post url, params: { service_review: edits.merge(amount: "100.01"), recalculate: "1" }
    assert_response :success
    assert_select "#service-review [data-over-request]", text: /多退 0\.01 元/
    post url, params: { service_review: edits, recalculate: "1" }
    assert_response :success
    assert_select "#service-review [data-panel='3'] [data-over-request]", text: /申请的 100 元多退 20 元/
    assert_select "#service-review textarea[required]", text: NOTE
    proof = css_select("#service-review input[name='service_review[ticket]']").first["value"]
    post url, params: { service_review: edits.merge(ticket: proof, amount: "208.01") }
    assert_response :unprocessable_content
    assert_equal "requested", @row.reload.service_refunds.sole["status"]
    post url, params: { service_review: edits.merge(ticket: proof) }
    assert_response :see_other
    assert_equal [ "approved", 12000 ], @row.reload.service_refunds.sole.values_at("status", "amount_cents")
    assert_equal 9000, @row.refunded
  end

  test "review steps use server projections and keep zero overrides and the note through a failed preview" do
    discounts
    claim(20000)
    sign_in @desk
    get admins_order_path(@row, review_number: @number, review_decision: "approve")
    assert_response :success
    assert_select "#service-review form[data-review-step='1']" do
      assert_select "nav button[type=button]", count: 3
      assert_select "[data-panel]", count: 3
      assert_select "[data-panel='2'] [role='group']", count: 4
      assert_select "select[data-enhanced-select][data-inline-dropdown]", count: 3
      assert_select "[data-finish][hidden] button[type=button][data-admin-submit]", text: /通过审核/
      assert_select "button[type=submit]", count: 0
    end
    proof = css_select("#service-review input[name='service_review[ticket]']").first["value"]
    edits = { number: @number, decision: "approve", amount: "50", party: "platform", commission: "193",
              return_points: "0", revoke_points: "0", coupon_action: "reissue", review_note: NOTE }
    post service_review_admins_order_path(@row), params: { service_review: edits, recalculate: "1" }
    assert_response :unprocessable_content
    assert_select "#service-review form[data-review-step='2']" do
      assert_select "[data-review-error]", text: /佣金/
      assert_select "[data-admin-submit][disabled]"
      assert_select "input#service_review_return_points[value='0']"
      assert_select "select#service_review_coupon_action option[selected][value=reissue]"
      assert_select "textarea", text: NOTE
    end
    post service_review_admins_order_path(@row), params: { service_review: edits.merge(level: "expired"), recalculate: "1" }
    assert_response :unprocessable_content
    assert_select "#service-review select#service_review_level option[disabled][selected]", text: /重新选择/
    edits[:commission] = "0"
    assert_no_difference([ "MembershipRecord.count", "PointOperation.count", "Coupon.count" ]) do
      post service_review_admins_order_path(@row), params: { service_review: edits, recalculate: "1" }
      assert_response :success
      assert_select "#service-review [data-panel='3']" do
        assert_select "[role=table]", text: /150 元.*豁免 50 分.*补发一张.*拟保留 0 元/m
        assert_select "textarea[required]", text: NOTE
      end
      current = css_select("#service-review input[name='service_review[ticket]']").first["value"]
      assert_not_equal proof, current
      post service_review_admins_order_path(@row), params: { service_review: edits.merge(ticket: proof) }
      assert_response :unprocessable_content
      assert_equal "requested", @row.reload.service_refunds.sole["status"]
      post service_review_admins_order_path(@row), params: { service_review: edits.merge(ticket: current) }
      assert_response :see_other
    end
    assert_equal "approved", @row.reload.service_refunds.sole["status"]
    assert_equal 0, @row.refunded
  end

  test "the approval dialog blocks a pending predecessor without converting rejection to a wizard" do
    complete
    previous(9000, "unknown")
    claim(9800)
    sign_in @desk
    get admins_order_path(@row, review_number: @number, review_decision: "approve")
    assert_select "#service-review [role=alert]", text: /前笔.*暂不能核准/
    assert_select "#service-review [data-admin-submit][disabled]"
    get admins_order_path(@row, review_number: @number, review_decision: "reject")
    assert_select "#service-review [data-panel]", count: 0
    assert_select "#service-review textarea[required]"
    assert_select "#service-review button[type=submit]:not([disabled])", text: /确认驳回/
  end

  test "same detail, versioned edit and scoped return, financial access remains separate" do
    complete
    claim(6800)
    sign_in @desk
    context = { owner: @buyer.id, patient: @patient.id, completion: "service_refund", page: 2 }
    get admins_order_path(@row, context.merge(review_number: @number, review_decision: "approve"))
    assert_response :success
    proof = css_select("#service-review input[name='service_review[ticket]']").first["value"]
    change = { decision: "approve", number: @number, ticket: proof, amount: "35", review_note: NOTE }
    post service_review_admins_order_path(@row, context), params: { service_review: change }
    assert_response :unprocessable_content
    assert_select "#service-review", text: /重新试算/
    change[:ticket] = css_select("#service-review input[name='service_review[ticket]']").first["value"]
    post service_review_admins_order_path(@row, context), params: { service_review: change }
    assert_redirected_to admins_order_path(@row, context.merge(anchor: "service-refund-#{@number}"))
    follow_redirect!
    assert_select "#service-refunds", text: /核准待出款/
    assert_select "#service-refunds", text: /#{NOTE}/
    post service_review_admins_order_path(@row, context), params: { service_review: change }
    assert_response :unprocessable_content
    get admins_refund_records_path
    assert_response :forbidden
    sign_out @desk
    sign_in create_authorized_admin!(username: "finance")
    get admins_orders_path(completion: "approved")
    assert_select "tbody tr", count: 1
    get admins_refund_records_path(status: "approved")
    assert_select ".modal", text: /核准金额\s*35 元/
    refute_includes response.body, NOTE
    get admins_payment_records_path
    assert_select ".modal", text: /售后占用\s*35 元/
    log = Log.find_by!(target_type: "Order", target_id: @row.id, action: "appointment.service_approved")
    get admins_operation_log_path(log)
    assert_response :success
    refute_includes response.body, NOTE
    assert_select "a[href=?]", admins_order_path(@row, anchor: "service-refund-#{@number}")
  end

  test "original net and prior actual grant recovery are applied once on cumulative full refund" do
    discounts
    number = Payments.generate_number
    Marketing::Checkout.refund!(user: @buyer, number: @row.order_no, refund: number,
      outcome: "success", cents: 5000, responsibility: :platform)
    @row.update!(refunded: 5000, refund_status: "partial", refund: { items: [
      { status: "succeeded", payment_no: @row.payment_no, refund_no: number, amount_cents: 5000, revoke_points: 50 }
    ] })
    claim(15000)
    q = estimate
    assert_equal [ 1000, 150, "return" ], q.actions.values_at("return_points", "revoke_points", "coupon_action")
    assert_equal 50, q.basis.dig("grant", "recovered")
    assert_equal 0, q.basis.dig("level", "after", "amount")
    decide(q)
    assert_raises(Marketing::Pending) do
      Marketing::Checkout.refund!(user: @buyer, number: @row.order_no, refund: @number,
        outcome: "success", cents: 15000, responsibility: :platform)
    end
    assert_equal 5000, @row.reload.refunded
    assert_equal "used", @coupon.reload.state
  end

  test "membership threshold and other pending progress are projected without changing the acquired level" do
    admin = create_authorized_admin!(username: "member_review")
    level = { "code" => "silver", "name" => "银卡", "enabled" => true, "rank" => 1, "auto" => true,
      "count" => 1, "amount" => 20000 }
    Memberships::Rules.publish!(actor: admin, version: Memberships::Rules.current.version, levels: [ level ],
      basis: "amount", mode: "difference", reason: "设置消费门槛")
    complete
    claim(6000)
    snapshot = estimate
    assert_equal "silver", snapshot.actions["level"]
    claim(5000)
    q = estimate
    assert_equal 18800, q.basis.dig("level", "after", "amount")
    assert_equal "basic", q.actions["level"]
    assert_equal "silver", Memberships::Account.read(@buyer).level["code"]
    edits = { "level" => "silver" }
    assert_raises(Catalog::Error) { decide(estimate(edits), changes: edits) }
    assert_no_difference([ "MembershipEvent.count", "MembershipRecord.count" ]) { decide(q) }
    assert_equal "silver", Memberships::Account.read(@buyer).level["code"]
  end

  test "stale grant, retained manual adjustments, malformed requests and disabled agent" do
    discounts
    claim(20000)
    q = estimate
    sign_in @desk
    body = { number: @number, decision: "approve", amount: "330", revoke_points: "23", review_note: NOTE }
    post service_review_admins_order_path(@row), params: { service_review: body, recalculate: "1" }
    assert_response :unprocessable_content
    assert_select "#service-review input[name='service_review[revoke_points]'][value='23']"
    assert_select "#service-review button[disabled][data-admin-submit]"
    assert_select "#service-review textarea", text: NOTE
    post service_review_admins_order_path(@row), params: { service_review: body.merge(untrusted: "approve") }
    assert_response :bad_request
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { decide(q) }
    assert_equal "requested", @row.reload.service_refunds.sole["status"]
  end

  test "rejecting one case never clears a different live dispute" do
    complete(confirm: false)
    claim
    @row.reload.update!(details: @row.details.merge("disputes" => [ { "submitted_at" => Time.current.iso8601 } ]))
    reject
    assert_equal [ "disputes" ], @row.reload.fulfillment["completion_blocks"]
    assert_nil @row.fulfillment["completion_due_at"]
  end

  test "confirmed commission evidence and manual hold do not change the recorded entitlement" do
    complete
    claim(2000)
    original = @row.reload.details["commission"].deep_dup
    assert_raises(Catalog::Error) { estimate("commission" => "1") }
    changes = { "party" => "user", "pause_commission" => "1" }
    quote = estimate(changes)
    assert_equal 23840, quote.suggestion.dig("actions", "commission_cents")
    assert_nil quote.actions["commission_cents"]
    assert_raises(Catalog::Error) { decide(quote, changes: changes) }
    decide(quote, changes: changes, note: NOTE)
    assert_equal original, @row.reload.details["commission"]
  end

  private

  def complete(confirm: true, discounted: false)
    serving(cash: true) unless discounted
    travel_to @at + 5.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@a, @row.id, version: version) if confirm
    @row.reload
  end

  def discounts
    @service.update!(price: 24000)
    @values[:service_version] = @service.lock_version
    grant_points(1000)
    @coupon = voucher(3000)
    @row = submit(choice: "coupon", coupon_id: @coupon.id, use_points: true)
    start(@row)
    notify(@row, data(@row))
    assert_response :success
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    begin_service
    complete(discounted: true)
    assert_equal 20000, @row.paid
  end

  def previous(amount, status)
    @row.update!(refunded: status == "succeeded" ? amount : 0, refund_status: status == "succeeded" ? "partial" : "processing",
      refund: { items: [ { status: status, payment_no: @row.payment_no, refund_no: Payments.generate_number, amount_cents: amount } ] })
  end

  def claim(cents = nil)
    preview = Refund.preview(@a, @row.id, requested_cents: cents)
    @number = Refund.request!(@b, @row.id, ticket: preview["ticket"], reason: "请核对本次陪同检查情况").fetch("refund_no")
  end

  def estimate(changes = {}) = Review.preview(@desk, @row.id, number: @number, changes: changes)
  def reject_quote = Review.preview(@desk, @row.id, number: @number, decision: "reject")
  def reject = decide(reject_quote, decision: "reject", note: NOTE)

  def decide(quote, **args)
    Review.decide!(@desk, @row.id, number: @number, ticket: quote.ticket, **args)
  end
end
