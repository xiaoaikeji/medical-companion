require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class AppointmentServiceRefundTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Refund = Appointments::ServiceRefund
  Completion = Appointments::Completion
  REASON = "约定的取报告环节未完成"

  setup { Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 }) }

  test "prior 90, request 249.99 and remaining 208 are separate, one replay even after exhaustion" do
    finish_original
    previous = prior(9000, "succeeded")
    stamp = @row.completed_at
    deadline = @row.fulfillment["review_due_at"]
    benefits = @row.details["benefits"].deep_dup
    quote = refund_quote(24999)
    assert_equal [ 24999, 20800, 20800, 20800 ], quote.values_at("requested_cents", "suggested_cents", "amount_cents", "ceiling_cents")
    assert_equal "pending", @row.reload.details.dig("commission", "status")
    assert_no_difference([ "PointOperation.count", "MarketingEvent.count", "MembershipRecord.count" ]) do
      result = submit_request(quote)
      assert_equal result, submit_request(quote, @a)
      assert_equal [ result ], Refund.history(@a, @row.id)
      assert_raises(Catalog::Error) { submit_request(quote, @b, "换一个理由") }
      assert_raises(Catalog::Error) { refund_quote(1) }
      assert_equal "requested", result["status"]
    end
    assert_equal previous, @row.reload.refund_items.first
    assert_equal [ 9000, "processing", "completed", stamp ], @row.values_at(:refunded, :refund_status, :status, :completed_at)
    assert_equal deadline, @row.fulfillment["review_due_at"]
    assert_equal benefits, @row.details["benefits"]
    assert_equal "paused", @row.details.dig("commission", "status")
    assert_nil @row.fulfillment["completion_due_at"]
    assert_equal [ 24999, 20800, 20800, "manual" ], item.values_at("requested_cents", "amount_cents", "suggested_cents", "decision")
    assert_equal "limit", item.dig("suggestion", "basis", "cash", "reason")
    assert_equal REASON, Refund.reason_for(@row, item)
    refute_includes @row.refund.to_json, REASON
    assert_equal 1, logs.count
    refute_includes logs.first.details.to_json, REASON
    assert_equal @buyer.id, logs.first.actor_id
    assert_equal @apps.first.id, @row.app_id
    assert_equal @apps.last.appid, UserApp.find(item["identity_id"]).appid
  end

  test "blank reserves maximum, a preview never pauses, blocker removal resumes only remaining seconds" do
    finish_original(confirm: false)
    travel 2.hours
    original = @row.fulfillment["completion_due_at"]
    quote = refund_quote
    assert_equal original, @row.reload.fulfillment["completion_due_at"]
    assert_empty @row.refund_items
    submit_request(quote)
    assert_not item.key?("requested_cents")
    assert_not item.key?("suggested_cents")
    assert_equal 29800, item["amount_cents"]
    assert_equal "manual", item.dig("suggestion", "basis", "cash", "reason")
    assert_equal 22.hours.to_i, @row.fulfillment["completion_remaining_seconds"]
    assert_equal :blocked, Completion.confirm!(@a, @row.id, version: version)
    travel 1.hour
    update_dispute("submitted_at")
    assert_equal %w[complaints refund], @row.fulfillment["completion_blocks"]
    travel 24.hours
    AppointmentCompletionWorker.new.perform
    assert_nil @row.reload.completed_at
    update_dispute("withdrawn_at")
    assert_equal [ "refund" ], @row.fulfillment["completion_blocks"]
    assert_equal 22.hours.to_i, @row.fulfillment["completion_remaining_seconds"]
    review = Appointments::ServiceRefundReview
    number = item["refund_no"]
    proof = review.preview(@desk, @row.id, number: number, decision: "reject")
    review.decide!(@desk, @row.id, number: number, decision: "reject", ticket: proof.ticket, note: "已核对服务记录")
    2.times { Completion.recheck!(@row.id) }
    assert_equal (Time.current + 22.hours).iso8601(6), @row.reload.fulfillment["completion_due_at"]
  end

  test "multiple applications consume only the remainder, concurrent unknown holds count once" do
    finish_original(confirm: false)
    prior(9000, "unknown")
    first = refund_quote(10001)
    other = refund_quote(5000)
    result = submit_request(first)
    assert_raises(Catalog::Error) { submit_request(other) }
    assert_equal 10001, item["suggested_cents"]
    assert_equal 20800, item.dig("suggestion", "basis", "cash", "ceiling_cents")
    travel 1.hour
    second = refund_quote(11000)
    assert_equal [ 19001, 10799, 10799 ], second.values_at("reserved_cents", "ceiling_cents", "amount_cents")
    submit_request(second)
    assert_equal result, submit_request(first)
    assert_equal 29800, @row.reload.refund_items.sum { |i| i["amount_cents"] }
    assert_equal 2, Refund.history(@b, @row.id).size
    assert_equal 2, logs.count
    assert_equal 24.hours.to_i, @row.fulfillment["completion_remaining_seconds"]
    assert_equal 0, @row.refunded
  end

  test "interruption is a finding, only the owner applies and prior requests reduce its reference" do
    serving(cash: true)
    assert_raises(Catalog::Error) { refund_quote }
    assert_equal "in_service", @row.reload.status
    travel 2.hours
    interrupt
    assert_raises(Catalog::Error) { refund_quote }
    resolve("partial", refund: "125", commission: "120")
    assert_empty @row.reload.refund_items
    finding = @row.fulfillment["termination"].deep_dup
    assert_equal 12500, refund_quote["suggested_cents"]
    submit_request(refund_quote(3000))
    submit_request(refund_quote)
    assert_equal [ 26800, 9500 ], item.values_at("amount_cents", "suggested_cents")
    assert_equal finding["closed_at"], item.dig("suggestion", "basis", "termination", "closed_at")
    assert_equal finding, @row.fulfillment["termination"]
    assert_equal 0, @row.refunded
    assert_equal 12000, @row.details.dig("commission", "cents")
    assert_equal "提前结束，已处理", Completion.summary(@b, @row.id)[:label]
    assert_raises(Catalog::Error) { refund_quote }
  end

  test "zero performance correction remains a cancellation and never becomes partial service" do
    serving(cash: true)
    interrupt
    resolve("not_started")
    assert_raises(Catalog::Error) { refund_quote }
    assert_empty @row.reload.service_refunds
    assert_equal "cancelled", @row.status
    assert @row.cash_refund_pending?
  end

  test "fully covered service is not a cash payment" do
    serving
    submit_end
    assert_raises(Catalog::Error) { refund_quote }
    assert_empty @row.reload.refund_items
  end

  test "wrong identity, other order, edited preview, revoked session, malformed inputs and stale version" do
    finish_original(confirm: false)
    [ @buyer.id, @session, @c, nil ].each do |actor|
      assert_raises(Patients::Denied) { Refund.preview(actor, @row.id) }
      assert_raises(Patients::Denied) { Refund.history(actor, @row.id) }
    end
    [ 0, -2, "2.0", 2.0, true, [], 2**64 ].each { |cents| assert_raises(Catalog::Error) { refund_quote(cents) } }
    quote = refund_quote(1)
    assert_raises(Catalog::Error) { submit_request(quote, @b, " ") }
    assert_raises(Catalog::Error) { submit_request(quote.merge("ticket" => quote["ticket"] + "x")) }
    assert_raises(Patients::Denied) { submit_request(quote, @c) }
    assert_raises(Patients::Denied) { Refund.request!(@a, @row.id + 1, ticket: quote["ticket"], reason: REASON) }
    UserApp.for_app(@apps.last).find_by!(user: @buyer).update!(sessions: {})
    assert_raises(Patients::Denied) { submit_request(quote) }
    Completion.confirm!(@a, @row.id, version: version)
    assert_raises(Catalog::Error) { submit_request(quote, @a) }
    assert_empty @row.reload.refund_items
    assert_equal "pending", @row.details.dig("commission", "status")
  end

  test "receipt in doubt, legacy ambiguity, wrong payment or mismatched totals cannot reserve" do
    finish_original
    quote = refund_quote(1500)
    @row.update!(payment: @row.payment.merge("issue" => "invalid"))
    assert_raises(Catalog::Error) { submit_request(quote) }
    @row.update!(payment: @row.payment.except("issue"))
    @row.update!(details: @row.details.merge("refund" => { "items" => [ { "status" => "unknown" } ] }))
    assert_raises(Catalog::Error) { refund_quote }
    @row.update!(details: @row.details.except("refund"))
    prior(9000, "succeeded")
    @row.refund_items.first["payment_no"] = Payments.generate_number
    @row.save!
    assert_raises(Catalog::Error) { refund_quote }
    @row.refund_items.first["payment_no"] = @row.payment_no
    @row.update!(refunded: 8999)
    assert_raises(Catalog::Error) { refund_quote }
    assert_empty @row.reload.service_refunds
  end

  test "log failure rolls back reservation, completion pause and its audit" do
    finish_original(confirm: false)
    quote = refund_quote
    original = @row.attributes
    callback = ->(log) { raise "audit" if log.action == "appointment.service_refund" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { submit_request(quote) }
    assert_equal original, @row.reload.attributes
    refute Log.exists?(action: "appointment.completion_paused", target_id: @row.id)
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "all original scopes show pending service, preserve filters and reject every cancellation action" do
    finish_original(confirm: false)
    result = submit_request(refund_quote)
    sign_in @desk
    base = { owner: @buyer.id, patient: @patient.id }
    [ {}, { owner: @buyer.id }, base ].each do |context|
      filters = context.merge(completion: "service_refund", app_id: @apps.first.id)
      get admins_orders_path(filters)
      assert_select "tbody tr", count: 1, text: /售后待审核/
      assert_select "tbody tr", text: /确认已暂停/
      refute_includes response.body, REASON
      get admins_order_path(@row, filters)
      assert_response :success
      assert_select "a[href=?]", admins_orders_path(filters)
      assert_select "#service-refunds", text: /#{REASON}/
      assert_select "#service-refunds", text: /未填写/
      assert_select "#service-refunds", text: /待客服定额/
      assert_select "#refund-review, #refund-follow-up, #service-refunds a", count: 0
    end
    get admins_orders_path(completion: "pricing")
    assert_select "tbody tr", count: 1
    get admins_orders_path(completion: "service_refund", app_id: @apps.last.id)
    assert_select "tbody tr", count: 0
    get admins_orders_path(cancellation: "requested")
    assert_select "tbody tr", count: 0
    get admins_order_path(@row, owner: @other.id)
    assert_response :not_found
    get admins_refund_records_path
    assert_response :forbidden
    post refund_review_admins_order_path(@row), params: { refund: { ticket: "forged" } }
    assert_response :unprocessable_content
    assert_raises(Catalog::Error) { Appointments::RefundReview.preview(@desk, @row.id) }
    assert_raises(Catalog::Error) do
      Appointments::RefundExecution.follow_up!(@desk, @row.id, version: version, refund_no: result["refund_no"], action: "reapply")
    end
    assert_nil Appointments::RefundReview.automatic!(@row.id)
    assert_raises(Payments::InvalidResult) { Appointments::RefundReceipt.new(@row.reload, result["refund_no"]) }
    assert_equal "requested", item["status"]
    assert_nil item["approval"]
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @other.id ]))
    get admins_order_path(@row)
    assert_response :not_found
    refute_includes response.body, REASON
  end

  test "finance distinguishes original amount, estimate and hold, links to exact request and omits the reason" do
    finish_original
    prior(9000, "succeeded")
    first = submit_request(refund_quote(10000))
    result = submit_request(refund_quote(15000), @a, "请再核实陪同安排")
    sign_in create_authorized_admin!(username: "finance_review")
    get admins_order_path(@row)
    assert_select "#service-refunds.gap-3 > section.card > .card-header", text: /服务售后/
    assert_select "#service-refunds > #service-refund-#{first['refund_no']}.card > .card-header", text: /下单人申请退款/
    assert_select "#service-refunds > #service-refund-#{result['refund_no']}.card > .card-body", text: /请再核实陪同安排/
    assert_select "#service-refunds .card-header .btn-sm", count: 0
    assert_select "#service-refund-#{first['refund_no']}", text: /当前上限\s*100 元/
    assert_select "#service-refund-#{result['refund_no']}", text: /其他占用\s*100 元/
    assert_select "#service-refund-#{result['refund_no']}", text: /当前上限\s*108 元/
    assert_select "#service-refund-#{result['refund_no']}", text: /申请金额\s*150 元/
    get admins_refund_records_path(q: result["refund_no"], status: "requested")
    assert_response :success
    assert_select "tbody tr", count: 1, text: /服务售后/
    assert_select ".modal", text: /实退现金\s*—/
    assert_select ".modal", text: /申请金额\s*150 元/
    assert_select ".modal", text: /本笔占用\s*108 元/
    assert_select ".modal a[href=?]", admins_order_path(@row, anchor: "service-refund-#{result['refund_no']}")
    refute_includes response.body, "请再核实陪同安排"
    get admins_payment_records_path(q: @row.payment_no)
    assert_select ".modal", text: /售后占用\s*208 元/
    assert_select ".modal", text: /累计已退\s*90 元/
    refute_includes response.body, REASON
    get admins_operation_log_path(logs.first)
    assert_response :success
    assert_select "a[href=?]", admins_order_path(@row, anchor: "service-refunds")
    assert_includes response.body, "100 元"
    refute_includes response.body, REASON
  end

  test "unfilled finance amount does not become the reservation" do
    finish_original
    result = submit_request(refund_quote)
    sign_in create_authorized_admin!(username: "records_desk", role: "operator")
    get admins_refund_records_path(q: result["refund_no"])
    assert_response :success
    assert_select "tbody tr", text: /未填写/
    assert_select ".modal", text: /申请金额\s*未填写/
    assert_select ".modal", text: /本笔占用\s*298 元/
    assert_select ".modal", text: /试算建议\s*待客服定额/
    refute_includes response.body, REASON
  end

  test "same buyer cannot transplant a ticket and duplicate references on another order require reconciliation" do
    finish_original
    prior(9000, "succeeded")
    quote = refund_quote(10000)
    other = submit(key: "another", at: @at + 2.days)
    assert_raises(Catalog::Error) { Refund.request!(@a, other.id, ticket: quote["ticket"], reason: REASON) }
    assert_empty other.reload.refund_items
    other.update!(refund: { items: [ @row.refund_items.first.merge("payment_no" => Payments.generate_number) ] })
    assert_raises(Catalog::Error) { submit_request(quote) }
    assert_empty @row.reload.service_refunds
  end

  test "an actual supplement keeps its own settlement and is not part of the original refund" do
    serving(cash: true)
    extra = settle(reserve, setup: false)
    travel_to extra.scheduled_at
    enter(extra)
    travel 1.hour
    as_worker { Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Completion.confirm!(@a, @row.id, version: version)
    before = extra.reload.attributes
    assert_raises(Patients::Denied) { Refund.preview(@a, extra.id) }
    submit_request(refund_quote(34800))
    assert_equal 29800, item["amount_cents"]
    assert_equal before, extra.reload.attributes
    assert_equal "pending", extra.details.dig("commission", "status")
    assert_equal "paused", @row.details.dig("commission", "status")
  end

  test "a new finding freezes submission and direct edits cannot change the original request" do
    finish_original
    quote = refund_quote(8000)
    @row.update!(details: @row.details.merge("extra_note" => "本单记录已更新"))
    assert_raises(Catalog::Error) { submit_request(quote) }
    submit_request(refund_quote(8000))
    current = item.deep_dup
    @row.service_refunds.first["amount_cents"] = 100
    refute @row.save
    assert_equal current, item
    @row.service_refunds.first["suggestion"]["basis"]["cash"]["ceiling_cents"] = 100
    refute @row.save
    assert_equal current, item
    @row.service_refunds.first["requested_cents"] = 9000
    refute @row.save
    assert_equal current, item
  end

  test "automatic completion preserves its original closing and review dates after a later request" do
    finish_original(confirm: false)
    travel 24.hours
    Completion.recheck!(@row.id, automatic: true)
    assert_equal "auto_completed", @row.reload.fulfillment["completion_method"]
    at = @row.completed_at
    due = @row.fulfillment["review_due_at"]
    travel 16.days
    submit_request(refund_quote(1))
    assert_equal 1, item["amount_cents"]
    assert_equal at, @row.completed_at
    assert_equal due, @row.fulfillment["review_due_at"]
    assert_nil @row.fulfillment["completion_due_at"]
  end

  private

  def finish_original(confirm: true)
    serving(cash: true)
    submit_end
    Completion.confirm!(@a, @row.id, version: version) if confirm
    @row.reload
  end

  def submit_end
    travel_to @at + 5.hours
    as_worker { Completion.submit!(@session, @row.id, **current(@row.reload)) }
    @row.reload
  end

  def interrupt
    as_worker { Completion.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
  end

  def resolve(result, **params)
    Completion.handle!(@desk, @row.id, version: version, decision: result, checks: %w[parties service],
      note: "已向双方核对实际情况", **params)
  end

  def refund_quote(cents = nil) = Refund.preview(@a, @row.id, requested_cents: cents)
  def submit_request(quote, actor = @b, reason = REASON) = Refund.request!(actor, @row.id, ticket: quote["ticket"], reason: reason)
  def logs = Log.where(action: "appointment.service_refund", target_type: "Order", target_id: @row.id)
  def item = @row.reload.service_refunds.last

  def update_dispute(field)
    @row.with_lock do
      (@row.details["complaints"] ||= { "report" => {} })["report"][field] = Time.current.iso8601(6)
      @row.save!
      Completion.recheck!(@row.id)
    end
    @row.reload
  end

  def prior(amount, state)
    success = state == "succeeded"
    @row.update!(refund_status: success ? "partial" : "processing", refunded: success ? amount : 0,
      refund: { items: [ { status: state, payment_no: @row.payment_no, refund_no: Payments.generate_number,
        amount_cents: amount, payer_refund_cents: success ? amount : nil } ] })
    @row.reload.refund_items.first
  end
end
