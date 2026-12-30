require "test_helper"
require_relative "../support/receipt_task_checks"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class AppointmentBenefitReviewTest < ActionDispatch::IntegrationTest
  include ReceiptTaskChecks
  include AppointmentService
  Flow = Appointments::Completion
  Request = Appointments::BenefitRequest
  Review = Appointments::BenefitReview
  NOTE = "门诊陪同环节经双方核对"

  test "points and coupon on one application appear once at the exact original section" do
    complete
    claim
    sign_in @desk
    get admins_tasks_path(desk: "aftercare", issue: "benefit", q: @number)
    assert_select "tbody tr", count: 1, text: /积分与券/
    link = css_select("tbody a").first["href"]
    assert_equal "benefit-#{@number}", URI(link).fragment
    assert_not_includes response.body, NOTE
    get link
    assert_select "#benefit-#{@number}"
    assert_select "a", text: "返回共享待办"
  end

  test "one ticket across two apps locks the origin and the applicant before the buyer" do
    complete
    extra = App.create!(provider: "wechat", status: "active", appid: "wx#{SecureRandom.hex(8)}")
    appointment_session(extra, @buyer)
    ticket = assert_binding_locks("UPDATE", 2) { Request.preview(@b, @row.id) }.fetch("ticket")
    submit = ->(session) { Request.request!(session, @row.id, ticket: ticket, reason: NOTE) }
    first = assert_binding_locks("UPDATE", 2) { submit.call(@b) }
    assert_equal first, assert_binding_locks("UPDATE", 1) { submit.call(@a) }
    @number = first.fetch("number")
    quote = assert_binding_locks("SHARE", 2) { estimate }
    assert_binding_locks("SHARE", 2) { decide(quote) }
    assert_equal @number, submit.call(@a).fetch("number")
    assert_equal [ "succeeded" ], @row.reload.benefit_reviews.pluck("status")
    assert_equal 5000, @buyer.reload.points
    assert_equal "available", @coupon.reload.state
    assert_equal 1, PointOperation.where(user: @buyer, kind: "return").count
    assert_equal 1, MarketingEvent.where(kind: "coupon", action: "return", number: @row.order_no).count
  end

  test "inactive applicant binding blocks review even if the booking app is still active" do
    complete
    proof = Request.preview(@a, @row.id).fetch("ticket")
    @number = Request.request!(@b, @row.id, ticket: proof, reason: NOTE).fetch("number")
    quote = estimate
    UserApp.for_app(@apps.last).find_by!(user: @buyer).update!(status: "disabled")
    assert_raises(Patients::Denied) { decide(quote) }
    assert_raises(Patients::Denied) { Request.request!(@b, @row.id, ticket: proof, reason: NOTE) }
    assert_equal "requested", @row.reload.benefit_reviews.sole["status"]
    assert_equal 0, @buyer.reload.points
    assert_equal "used", @coupon.reload.state
  end

  test "real stacked checkout and two partial returns keep original completion, balances and payment history separate" do
    complete
    original = @row.attributes.slice("checkout", "payment", "paid", "refunded", "refund", "status", "completed_at")
    details = @row.details
    assert_equal 0, @row.paid
    assert_nil @row.payment_no
    proof = Request.preview(@a, @row.id).fetch("ticket")
    accepted = Request.request!(@b, @row.id, ticket: proof, reason: NOTE)
    assert_equal accepted, Request.request!(@a, @row.id, ticket: proof, reason: NOTE)
    @number = accepted.fetch("number")
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_raises(Catalog::Error) { Appointments::ServiceRefund.preview(@a, @row.id) }
    assert_raises(Marketing::Pending) do
      Marketing::Checkout.refund!(user: @buyer, number: @row.order_no, refund: "void", outcome: "success", cents: 0, responsibility: :platform)
    end
    assert_no_difference [ "PointOperation.count", "MarketingEvent.count", "Log.count", "@row.reload.lock_version" ] do
      assert_equal 5000, estimate.basis.dig("points", "remaining")
    end
    changes = { "return_points" => "2400" }
    quote = estimate(changes)
    assert_equal [ 2000, 400 ], quote.actions["credits"].values
    assert_raises(Catalog::Error) { decide(quote, changes: changes) }
    assert_raises(Catalog::Error) { decide(quote) }
    result = decide(quote, changes: changes, note: NOTE)
    assert_equal "succeeded", result["status"]
    assert_equal 2400, @buyer.reload.points
    assert_equal "available", @coupon.reload.status
    assert_raises(Catalog::Error) { decide(quote, changes: changes, note: NOTE) }
    Marketing::Coupons.hold!(user: @buyer, coupon: @coupon, number: "other", lines: [ { item: @service.code, cents: 29800 } ])
    claim
    assert_equal 2600, estimate.basis.dig("points", "remaining")
    assert estimate.basis.dig("coupon", "reused")
    assert_equal [ "none" ], estimate.basis.dig("coupon", "options")
    assert_raises(Catalog::Error) { estimate("coupon_action" => "reissue") }
    assert_raises(Catalog::Error) { estimate("return_points" => "2601") }
    decide(estimate)
    assert_equal 5000, @buyer.reload.points
    assert_equal "other", @coupon.reload.order_number
    assert_equal "held", @coupon.state
    assert_equal 2, Request.history(@a, @row.id).size
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_equal original, @row.reload.attributes.slice(*original.keys)
    assert_equal details, @row.details.except("benefit_review")
    assert_empty @row.refund_items
    refute_includes @row.details.to_json, NOTE
    refute_includes Log.where(target_id: @row.id).pluck(:details).to_json, NOTE
    assert_raises(ActiveRecord::RecordInvalid) { @row.update!(details: details) }
  end

  test "coupon only, expiry invalidates the quote and platform reissues once" do
    complete(29800)
    claim
    quote = estimate
    refute quote.basis.key?("points")
    assert_equal "return", quote.actions["coupon_action"]
    travel 3.days
    assert_raises(Catalog::Error) { decide(quote) }
    assert estimate.basis["blocked"]
    assert_raises(Catalog::Error) { decide(estimate) }
    changes = { "party" => "platform" }
    plan = estimate(changes)
    assert_equal "reissue", plan.actions["coupon_action"]
    assert_raises(Catalog::Error) { estimate(changes.merge("coupon_action" => "return")) }
    result = decide(plan, changes: changes)
    replacement = Coupon.find(result.fetch("replacement_coupon_id"))
    assert_equal @coupon.snapshot, replacement.snapshot
    assert_equal @coupon.id, replacement.replacement_for_id
    assert_equal @buyer.id, replacement.user_id
    assert_equal 7.days.from_now, replacement.expires_at
    assert_equal "replaced", @coupon.reload.state
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_empty PointOperation.where(user: @buyer, kind: "return")
  end

  test "expired points follow the original user's first extension and never credit a discarded share" do
    complete(0)
    claim
    travel 3.days
    assert estimate.basis["blocked"]
    refute estimate.basis.key?("coupon")
    changes = { "return_points" => "1000", "party" => "user" }
    decide(estimate(changes), changes: changes, note: NOTE)
    expiry = 7.days.from_now
    assert_equal expiry, PointOperation.where(user: @buyer, kind: "return").sole.entries.sole.expires_at
    travel 8.days
    claim
    options = { "party" => "user" }
    quote = estimate(options)
    assert_equal 27800, quote.actions.fetch("credited_points")
    assert_equal 1000, quote.actions.fetch("discarded").values.sum
    assert_equal 28800, estimate("party" => "platform").actions.fetch("credited_points")
    decide(quote, changes: options)
    assert_equal 27800, @buyer.reload.points
    assert_equal 1, Points::Book.read(@buyer).extensions.size
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
  end

  test "no cash, no card, no unfinished order or customer impersonation through other sessions" do
    serving(cash: true)
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    travel 4.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@b, @row.id, version: version)
    assert_raises(Catalog::Error) { Request.preview(@b, @row.id) }
    assert_raises(Patients::Denied) { Request.preview(@desk, @row.id) }
    assert_raises(Patients::Denied) { Request.history(@c, @row.id) }
  end

  test "application and approval recheck scope, app, owner, current balance and module switches" do
    complete
    proof = Request.preview(@b, @row.id).fetch("ticket")
    assert_raises(Patients::Denied) { Request.request!(@c, @row.id, ticket: proof, reason: NOTE) }
    assert_raises(Catalog::Error) { Request.request!(@a, @row.id, ticket: proof, reason: "") }
    grant_points(3)
    assert_raises(Catalog::Error) { Request.request!(@a, @row.id, ticket: proof, reason: NOTE) }
    claim
    plan = estimate
    grant_points(5)
    assert_raises(Catalog::Error) { decide(plan) }
    original, coupons = Points.policy, Marketing.coupons
    Points.policy = nil
    assert_raises(Catalog::Error) { estimate }
    Points.policy = original
    Marketing.coupons = nil
    assert_raises(Catalog::Error) { estimate }
    Marketing.coupons = coupons
    plan = estimate
    other = create_authorized_admin!(username: "review_operator", role: "operator")
    assert_raises(Catalog::Error) { Review.decide!(other, @row.id, number: @number, ticket: plan.ticket) }
    @identity.update!(status: "disabled")
    assert_raises(Patients::Denied, Catalog::Error) { decide(plan) }
    @identity.update!(status: "active")
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { decide(plan) }
    assert_equal 8, @buyer.reload.points
    assert_equal "used", @coupon.reload.state
  ensure
    Points.policy = original if original
    Marketing.coupons = coupons if coupons
  end

  test "late coupon conflict retains processed points, only the unprocessed action can retry" do
    complete
    claim
    coupon_id = @coupon.id
    callback = ->(coupon) { raise Marketing::Pending if coupon.id == coupon_id && coupon.state == "available" }
    Coupon.set_callback(:update, :before, callback)
    item = decide(estimate)
    assert_equal "pending", item["status"]
    assert_equal [ "coupon" ], item["follow_up"].keys
    assert_equal 5000, @buyer.reload.points
    assert_receipt_progress "restore"
    check_receipt_link("remedies", "benefit", @number, "benefit-#{@number}")
    assert_raises(Catalog::Error) { Request.preview(@b, @row.id) }
    Coupon.skip_callback(:update, :before, callback)
    callback = nil
    quote = Review.preview(@desk, @row.id, number: @number, decision: "retry")
    assert quote.basis.dig("coupon", "reserved")
    assert_no_difference "PointOperation.count" do
      assert_equal "succeeded", decide(quote, decision: "retry")["status"]
    end
    assert_equal "available", @coupon.reload.status
    assert_raises(Catalog::Error) { decide(quote, decision: "retry") }
    assert_receipt_progress
  ensure
    Coupon.skip_callback(:update, :before, callback) if callback
  end

  test "audit failure rolls back both ledgers and reviewer, rejection needs a note" do
    complete
    claim
    quote = estimate
    callback = ->(log) { raise "audit" if log.action == "appointment.benefit_approved" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { decide(quote) }
    assert_equal "requested", @row.reload.benefit_reviews.sole["status"]
    assert_equal "used", @coupon.reload.state
    assert_equal 0, @buyer.reload.points
    reject = Review.preview(@desk, @row.id, number: @number, decision: "reject")
    assert_raises(Catalog::Error) { decide(reject, decision: "reject") }
    assert_equal "rejected", decide(reject, decision: "reject", note: NOTE)["status"]
    assert_equal "used", @coupon.reload.state
    assert_equal 0, @buyer.reload.points
    claim
    assert_equal 5000, estimate.actions["return_points"]
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "current and earlier applications share one layout, with stage headings and long text controls" do
    complete
    claim
    first = @number
    decide(Review.preview(@desk, @row.id, number: first, decision: "reject"), decision: "reject", note: NOTE)
    claim
    sign_in @desk
    get admins_order_path(@row)
    past, current = "#benefit-#{first}", "#benefit-#{@number}"
    assert_select "#benefit-reviews > details.record-history:not([open]) > summary", text: /退分退券历史\s*1 笔/
    assert_select "details.record-history #{past}"
    assert_equal %w[申请信息], css_select("#{current} [data-field-group]").map { _1["data-field-group"] }
    assert_select "#{current} h4", count: 0
    assert_equal %w[申请信息 审核处理], css_select("#{past} [data-field-group]").map { _1["data-field-group"] }
    assert_select "#{past} h4", count: 2
    [ past, current ].each do |card|
      assert_select "#{card} dt", text: "积分抵扣"
      assert_select "#{card} dt", text: "优惠券抵扣"
      assert_select "#{card} dd a", text: /原券记录/
      assert_select "#{card} [data-long-text-body]#long-#{card.delete_prefix('#benefit-')}-reason", text: NOTE
    end
    assert_select "#{past} [data-long-text]", count: 2
    assert_select "#{current} [data-long-text]", count: 1
    assert_select "[data-long-text] > button[hidden][aria-expanded=false]", count: 3
    assert_select "script[src*='admins/long_text']", count: 1
  end
  test "all three order entrances retain list scope, enforce fresh estimates and link only real operations" do
    complete
    claim
    sign_in @desk
    list = { completion: "service_refund" }
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |origin|
      get admins_orders_path(list.merge(origin))
      assert_response :success
      assert_select "tbody tr", text: /权益待审核/
      get admins_order_path(@row, origin.merge(benefit_number: @number, benefit_decision: "approve"))
      assert_response :success
      assert_select "#benefit-review select[data-enhanced-select]", count: 2
      assert_select "#benefit-reviews > #benefit-#{@number}.card > .card-header .btn:not(.btn-sm)", count: 2
      assert_select "#benefit-review", text: /返还 5000 分/
      assert_select "#benefit-review", text: /#{NOTE}/
      assert_select "#service-review", count: 0
    end
    context = list.merge(owner: @buyer.id, patient: @patient.id, page: 2)
    submit = benefit_review_admins_order_path(@row, context)
    changes = { number: @number, decision: "approve", ticket: css_select("#benefit_review_ticket").first["value"], return_points: "1800" }
    post submit, params: { benefit_review: changes }
    assert_response :unprocessable_content
    assert_select "#benefit-review", text: /已变化/
    assert_select "#benefit-review textarea[required]"
    assert_equal 0, @buyer.reload.points
    post submit, params: { recalculate: "1", benefit_review: changes }
    assert_response :success
    changes.merge!(ticket: css_select("#benefit_review_ticket").first["value"], review_note: NOTE)
    post submit, params: { benefit_review: changes }
    assert_redirected_to admins_order_path(@row, context.merge(anchor: "benefit-reviews"))
    follow_redirect!
    assert_select "#benefit-reviews", text: /实际返分\s*1800 分/
    assert_select "#benefit-reviews", text: /已退回原券/
    assert_select "#benefit-reviews [data-field-group='返还结果'] dd a", text: /返分明细/
    assert_select "#benefit-reviews form", count: 0
    assert_empty @row.reload.refund_items
    post submit, params: { benefit_review: changes }
    assert_response :unprocessable_content
    assert_equal 1800, @buyer.reload.points
    get admins_orders_path(list)
    assert_select "tbody tr", count: 0
    get admins_refund_records_path
    assert_response :forbidden
    get admins_benefit_path("coupon", @coupon)
    assert_select "#events", text: /售后编号/
    assert_select "#events a[href*='benefit-#{@number}']"
    op = @row.benefit_reviews.last.dig("applied", "points", "operation_id")
    get admins_user_points_path(@buyer, operation: op)
    assert_select "td.point-kind", text: /权益退分/
    assert_select "details[open] a[href*='benefit-#{@number}']"
    log = Log.find_by!(action: "appointment.benefit_approved", target_id: @row.id)
    get admins_operation_log_path(log)
    assert_response :success
    assert_select "a[href*='benefit-reviews']"
    refute_includes response.body, NOTE
    assert_includes response.body, "实际返分"
    assert_includes response.body, @number
    travel 3.days
    get admins_benefit_path("coupon", @coupon)
    assert_select "form[action*='adjust']", count: 0
    patch adjust_admins_benefit_path("coupon", @coupon), params: { adjustment: {
      number: @row.order_no, reason: NOTE, deadline: Date.tomorrow.iso8601 } }
    refute Coupon.exists?(replacement_for: @coupon)
    assert_raises(Marketing::Error) do
      Marketing::Coupons.replace!(coupon: @coupon, user: @buyer, number: @row.order_no, actor: @desk,
        reason: NOTE, expires_at: 2.days.from_now)
    end
    refute Coupon.exists?(replacement_for: @coupon)
  end

  test "supplement, unverified cash status, card and false proof cannot reach the covered return path" do
    serving
    extra = settle(reserve)
    assert_raises(Patients::Denied) { Request.preview(@a, extra.id) }
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_raises(Catalog::Error) { Request.request!(@a, @row.id, ticket: "false", reason: NOTE) }
  end

  test "card settlement stays on the separate original redemption path" do
    @row = booked(card: pass_card)
    begin_service
    travel 4.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@b, @row.id, version: version)
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_empty @row.reload.benefit_reviews
    assert PassEntry.exists?(number: @row.order_no, kind: "use", state: "confirmed")
  end

  test "two original appointments from one customer keep their own tickets, coupons and decisions" do
    complete(29800)
    ticket = Request.preview(@a, @row.id)["ticket"]
    claim
    decision = estimate
    @at += 6.hours
    other = booked(key: "afternoon", at: @at)
    travel_to @at
    confirmed(other.reload)
    as_worker { verify(other, read_code(other)) }
    travel 4.hours
    as_worker { Flow.submit!(@session, other.id, **current(other.reload)) }
    Flow.confirm!(@b, other.id, version: other.reload.lock_version)
    assert_raises(Catalog::Error) { Request.request!(@b, other.id, ticket: ticket, reason: NOTE) }
    other_ticket = Request.preview(@b, other.id)["ticket"]
    receipt = Request.request!(@a, other.id, ticket: other_ticket, reason: NOTE)
    assert_raises(Catalog::Error) { Review.decide!(@desk, other.id, number: receipt["number"], ticket: decision.ticket) }
    assert_raises(Catalog::Error) { Review.preview(@desk, other.id, number: @number) }
    decide(decision)
    assert_equal "available", @coupon.reload.state
    assert_equal "used", Coupon.find(other.checkout.fetch("coupon_id")).state
    assert_equal "requested", other.reload.benefit_reviews.sole["status"]
  end

  test "cash evidence conflicts, legacy unresolved refunds and scope withdrawal cannot reuse an approval" do
    complete
    claim
    plan = estimate
    assert_raises(Catalog::Error) { Review.preview(@desk, @row.id, number: "other") }
    assert_raises(Catalog::Error) { estimate("amount" => "1") }
    assert_raises(Catalog::Error) { decide(plan, decision: "reject", note: NOTE) }
    assert_raises(Catalog::Error) { decide(estimate("return_points" => "0", "coupon_action" => "none"),
      changes: { "return_points" => "0", "coupon_action" => "none" }, note: NOTE) }
    other = create_authorized_admin!(username: "review_other", role: "operator")
    setting = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    setting.update!(settings: setting.settings.merge("app_ids" => [ @apps.last.id ]))
    assert_raises(Patients::Denied) { decide(plan) }
    sign_in @desk
    get admins_order_path(@row, benefit_number: @number, benefit_decision: "approve")
    assert_response :not_found
    sign_in @desk
    post benefit_review_admins_order_path(@row), params: { benefit_review: { number: @number, decision: "approve", ticket: plan.ticket } }
    assert_response :not_found
    assert_equal "requested", @row.reload.benefit_reviews.sole["status"]
    @row.update!(payment: @row.payment.merge("issue" => "unknown"))
    assert_raises(Catalog::Error) { Review.preview(other, @row.id, number: @number) }
    @row.update!(payment: @row.payment.except("issue"), details: @row.details.merge("refund" => { "items" => [ { "status" => "processing" } ] }))
    assert_raises(Catalog::Error) { Review.preview(other, @row.id, number: @number) }
    assert_equal "used", @coupon.reload.state
  end

  test "in flight batch shares remain reserved and retry cannot silently extend a newly expired batch" do
    complete
    claim
    callback = ->(op) { raise Points::Pending if op.kind == "return" }
    PointOperation.set_callback(:create, :before, callback)
    changes = { "party" => "platform" }
    result = decide(estimate(changes), changes: changes)
    assert_equal "pending", result["status"]
    assert_equal [ "points" ], result["follow_up"].keys
    PointOperation.skip_callback(:create, :before, callback)
    callback = nil
    assert_equal "available", @coupon.reload.status
    args = { number: @number, decision: "retry" }
    retry_plan = Review.preview(@desk, @row.id, **args)
    assert_equal 5000, retry_plan.basis["held_returns"]
    assert_equal 0, retry_plan.basis["points"]["remaining"]
    travel 3.days
    assert_raises(Catalog::Error) { decide(retry_plan, decision: "retry") }
    current = Review.preview(@desk, @row.id, **args)
    assert_equal "pending", decide(current, decision: "retry")["status"]
    assert_equal 0, @buyer.reload.points
    assert_equal 1, @coupon.marketing_events.where(action: "return").count
  ensure
    PointOperation.skip_callback(:create, :before, callback) if callback
  end

  test "a separate open dispute survives a points-only adjustment and rejection" do
    complete
    dispute = { "submitted_at" => Time.current.iso8601, "status" => "open" }
    @row.update!(details: @row.details.merge("disputes" => [ dispute ]))
    claim
    changes = { "coupon_action" => "none" }
    assert_equal "succeeded", decide(estimate(changes), changes: changes, note: NOTE)["status"]
    assert_equal [ dispute ], @row.reload.details["disputes"]
    assert_equal "completed", @row.status
    claim
    assert_equal 0, estimate.basis["points"]["remaining"]
    assert_equal "return", estimate.actions["coupon_action"]
    quote = Review.preview(@desk, @row.id, number: @number, decision: "reject")
    decide(quote, decision: "reject", note: NOTE)
    assert_equal [ dispute ], @row.reload.details["disputes"]
  end

  private

  def assert_binding_locks(mode, count)
    locks = []
    owner = Thread.current
    capture = lambda do |*args|
      event = args.last
      sql = event[:sql]
      next unless Thread.current == owner && sql.match?(/FROM "(user_apps|users)" .*FOR (UPDATE|SHARE)/)
      locks << [ sql, event[:row_count] ]
    end
    result = ActiveSupport::Notifications.subscribed(capture, "sql.active_record") { yield }
    assert_match(/FROM "user_apps" .*ORDER BY "user_apps"."id" ASC FOR #{mode}/, locks.first.first)
    assert_equal count, locks.first.last
    assert locks.any? { |sql, _| sql.match?(/FROM "users" .*FOR UPDATE/) }
    result
  end

  def complete(discount = 24800)
    @service.update!(rules: @service.rules.merge("points" => { "redeem" => true, "cap" => 100, "per_yuan" => 100, "reward" => 1 }))
    args = { key: "benefit", values: @values.merge(at: @at, service_version: @service.lock_version, requested_taker_id: @taker.id) }
    @coupon = voucher(discount) if discount.positive?
    if discount < 29800
      Points::Ledger.new(@buyer).grant!(key: SecureRandom.hex, source: "service", number: SecureRandom.hex,
        app: @apps.first, amount: 2000, days: 2, remark: "陪诊赠分")
      grant_points(29800 - discount - 2000)
    end
    choice = { choice: @coupon ? "coupon" : "none", coupon_id: @coupon&.id, use_points: discount < 29800 }.compact
    ticket = @intake.preview(**args, **choice).ticket
    @row = @intake.record!(**args, ticket: ticket)
    @pay.cover!(@row.id, ticket: ticket)
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    begin_service
    travel 4.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@b, @row.id, version: version)
    @row.reload
  end

  def claim
    proof = Request.preview(@a, @row.id).fetch("ticket")
    @number = Request.request!(@a, @row.id, ticket: proof, reason: NOTE).fetch("number")
  end

  def estimate(changes = {}) = Review.preview(@desk, @row.id, number: @number, changes: changes)
  def decide(quote, **args) = Review.decide!(@desk, @row.id, number: @number, ticket: quote.ticket, **args)
end
