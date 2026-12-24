require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class AppointmentCancellationTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include Devise::Test::IntegrationHelpers

  Flow = Appointments::Cancellation
  Refund = Appointments::CancellationRefund

  setup do
    prepare_appointments
    arrival_setup
    @values[:service_version] = @service.lock_version
    @values[:at] = @at
    sign_in @desk
  end

  def cancel(row, session = @b, reason: "time", note: nil)
    Flow.request!(session, row.id, version: row.lock_version, reason: reason, note: note)
  end

  def cash
    row = record(@a, "cash", requested_taker_id: @taker.id)
    identity = UserApp.for_app(@apps.first).find_by!(user: @buyer)
    row.update!(payment_no: Payments.generate_number, payment: { channel: "wechat", version: "v3", config_ref: SecureRandom.hex(32),
      mch_id: "900000024", appid: identity.appid, app_id: @apps.first.id, identity_id: identity.id, payer_id: identity.openid, prepay_attempted: true })
    Appointments::PaymentReceiver.locked(Order.where(id: row.id)) do |order|
      Appointments::PaymentReceiver.new(order).apply!(kind: :payment, state: "SUCCESS", paid_at: Time.current.floor,
        paid_cents: row.payable, transaction_id: "4200#{SecureRandom.random_number(10**18)}")
    end
    row.reload
  end

  def with_evidence
    original = Refund.evidence_reader
    Refund.evidence_reader = lambda do |row|
      { order_id: row.id, payment_no: row.payment_no, reference: "verified", party: "user", not_arrived: true,
        no_complaint: true, no_dispute: true, no_compensation: true, no_pending_gift: true, no_anomaly: true }
    end
    yield
  ensure
    Refund.evidence_reader = original
  end

  test "only the active buyer can cancel a family order with a reason and a current revision" do
    row = record(@a, "request", at: @at + 11.hours, accept_coordination: true)
    assert_raises(Patients::Denied) { cancel(row, nil) }
    assert_raises(Patients::Denied) { cancel(row, @c) }
    assert_raises(Catalog::Error) { cancel(row, reason: " ") }
    assert_raises(Catalog::Error) { cancel(row, note: "12345678900") }
    assert_raises(Catalog::Error) { Flow.request!(@a, row.id, version: -1, reason: "time") }
    result = cancel(row, note: "复诊日期已改")
    assert_equal [ "cancelled", "closed" ], result.values_at(:status, :payment_status)
    assert_equal "cancelled", result.coordination["state"]
    assert_equal [ "user", @buyer.id, "unknown", "time" ], result.cancellation.values_at("initiator_type", "initiator_id", "party", "reason")
    assert_empty result.refund_items
    assert_equal result.cancellation, cancel(row, @a, note: "复诊日期已改").cancellation
    assert_not_includes Log.where(target_type: "Order", target_id: row.id).pluck(:details).to_json, "复诊日期已改"
    UserApp.for_app(@apps.last).find_by!(user: @buyer).update!(status: "disabled")
    assert_raises(Patients::Denied) { cancel(row, note: "复诊日期已改") }
  end

  test "unpaid cancellation releases only this reservation and frozen benefits once" do
    grant_points(500)
    coupon = voucher
    intake = Appointments::Intake.new(@a)
    args = { key: "unpaid", values: @values.merge(requested_taker_id: @taker.id) }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: coupon.id, use_points: true).ticket
    row = intake.record!(**args, ticket: ticket)
    2.times { cancel(row) }
    assert_equal "closed", row.reload.payment_status
    assert row.cancellation["closed_at"]
    assert_equal "released", row.assignment.dig("hold", "status")
    assert_equal "available", coupon.reload.state
    assert_equal 1, PointOperation.where(kind: "release").count
    assert_empty row.refund_items
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
  end

  test "pending zero settlement releases a real card hold without any redemption or payment" do
    card = pass_card
    intake = Appointments::Intake.new(@a)
    args = { key: "card", values: @values }
    quote = intake.preview(**args, choice: "card", card_id: card.id, bucket: "office")
    row = intake.record!(**args, ticket: quote.ticket)
    2.times { cancel(row) }
    assert_nil card.reload.activated_at
    assert_equal "closed", card.pass_entries.sole.state
    assert_equal "paid", card.pass_purchase.state
    assert_nil row.reload.payment_no
    assert_empty row.refund_items
    assert_raises(Payments::Error) { Appointments::Payment.new(@a).cover!(row.id, ticket: quote.ticket) }
  end

  test "a pending invitation cannot be accepted after cancellation" do
    row = booked(accept: false)
    args = current(row)
    cancel(row)
    as_worker do
      assert_raises(Patients::Denied) { Appointments::InvitationAccess.read(@session, id: row.id, attempt: args[:attempt]) }
      assert_raises(Patients::Denied) { Appointments::Dispatch.respond!(@session, id: row.id, **args, answer: :accept) }
    end
    assert_equal "available", Coupon.find(row.checkout["coupon_id"]).state
    assert_equal 1, MarketingEvent.where(action: "refund", number: "undo.#{row.order_no}").count
    assert_empty row.reload.refund_items
    refute row.details.dig("unfulfilled", "benefits_pending")
  end

  test "arrival proof is archived, authorization and old code end, cancellation notice stays pending" do
    row = booked(card: pass_card)
    confirmed(row)
    args = current(row)
    code = read_code(row)
    cancel(row)
    assert_nil row.reload.taker_id
    assert_empty row.fulfillment
    assert_nil row.details["arrival_history"].sole["verification"]
    assert_raises(Patients::Denied) { as_worker { Arrival.verify!(@session, row.id, **args, code: code) } }
    assert_raises(Patients::Denied, Catalog::Error) { read_code(row) }
    assert_raises(Patients::Denied) { as_worker { Appointments::InvitationAccess.assigned(@session, id: row.id, attempt: args[:attempt]) } }
    log = Log.find_by!(target_type: "Order", target_id: row.id, action: "appointment.cancel_confirmed")
    assert_equal :pending, Appointments::InvitationNotice.publish(log.id)
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
  end

  test "failed audit restores original verification, card and schedule" do
    card = pass_card
    row = booked(card: card)
    confirmed(row)
    before = read_code(row)
    callback = ->(log) { raise "no audit" if log.action == "appointment.cancel_confirmed" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { cancel(row) }
    assert_equal before, read_code(row.reload)
    assert_empty row.cancellation
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    assert_equal @taker.id, row.taker_id
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "service already started cannot enter pre-service cancellation" do
    row = booked
    travel_to @at
    confirmed(row)
    handle(row, "assist")
    assert_raises(Catalog::Error) { cancel(row.reload) }
    assert_equal "in_service", row.reload.status
    assert_empty row.cancellation
  end

  test "cash is reserved once, manual with missing evidence, with scope preserved through finance and review" do
    row = cash
    result = cancel(row)
    item = result.cancellation_request
    assert_match Payments::NUMBER, item["refund_no"]
    assert_equal [ "requested", "manual", "evidence", row.paid ], item.values_at("status", "decision", "review_reason", "amount_cents")
    assert_equal 0, result.refunded
    assert_equal [ item ], cancel(row, @a).refund_items
    assert_equal row.payment, result.payment
    assert_nil result.assignment["direct_pending"]
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |scope|
      get admins_orders_path(scope.merge(cancellation: "refund"))
      assert_response :success
      assert_select "td.marketing-status .badge", text: "已取消", count: 1
      assert_select "td[data-label=支付状态]", text: /全退待办理/
      get admins_order_path(row, scope.merge(cancellation: "refund"))
      assert_select "#cancellation", text: /#{item['refund_no']}/
      assert_select "#cancel-review form select[name=party][required][data-enhanced-select=single][data-inline-dropdown]"
      assert_select "script[src*='admins/enhanced_select']", count: 1
      assert_select "#cancellation a", text: /查看退款记录/, count: 0
    end
    get admins_refund_records_path
    assert_response :forbidden
    sign_in create_authorized_admin!(username: "finance")
    get admins_refund_records_path(q: item["refund_no"], status: "requested")
    assert_response :success
    assert_select "tbody tr", count: 1, text: /待审核/
    assert_select ".modal a[href=?]", admins_order_path(row, anchor: "cancellation")
    get admins_payment_records_path(q: item["payment_no"])
    assert_select ".modal", text: /已登记退款申请/
    sign_in @desk
    args = { version: result.lock_version, party: "platform", review_note: "排班与原约定不一致" }
    url = cancellation_review_admins_order_path(row, owner: @buyer.id, patient: @patient.id, cancellation: "refund")
    post url, params: args
    assert_redirected_to admins_order_path(row, owner: @buyer.id, patient: @patient.id, cancellation: "refund", anchor: "cancellation")
    assert_equal "platform", result.reload.cancellation["party"]
    post url, params: args.merge(party: "user")
    assert_equal "platform", result.reload.cancellation["party"]
    assert_equal 0, result.refunded
    review = Log.where(action: "appointment.cancel_reviewed", target_type: "Order", target_id: row.id).sole
    get admins_operation_logs_path(operation: review.action)
    assert_response :success
    assert_select "option[selected][value=?]", review.action, text: "核实取消责任"
    assert_select "tbody tr", count: 1, text: /核实取消责任/
    assert_select "option[value=?]", "appointment.cancel_confirmed", count: 0
    get admins_operation_log_path(review)
    assert_select "a[href=?]", admins_order_path(row, anchor: "cancellation")
    refute_includes response.body, args[:review_note]
  end

  test "revoked or narrowed handler scope cannot determine responsibility" do
    row = cancel(cash)
    settings = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    settings.update!(settings: settings.settings.merge("app_ids" => [ @apps.last.id ]))
    args = { version: row.lock_version, party: "platform", note: "核实原安排" }
    assert_raises(ActiveRecord::RecordNotFound) { Flow.review!(@desk, row.id, **args) }
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { Flow.review!(@desk, row.id, **args) }
    assert_equal "unknown", row.reload.cancellation["party"]
  end

  test "departure alone is not arrival, all evidence must still be present at execution" do
    row = cash
    row.update!(details: row.details.merge("fulfillment" => { "departed_at" => Time.current.iso8601 }))
    with_evidence do
      item = cancel(row).cancellation_request
      assert_equal "auto_service", item["decision"]
      assert_equal :auto_service, Refund.recheck!(row.id, item["refund_no"])
      row.reload.update!(details: row.details.merge("complaints" => [ { "submitted_at" => Time.current.iso8601 } ]))
      assert_equal :manual, Refund.recheck!(row.id, item["refund_no"])
      assert_equal "manual", row.reload.cancellation_request["decision"]
      assert_equal 0, row.refunded
    end
  end

  [ "arrived_at", "checkin", "compensations", "risks" ].each do |fact|
    test "#{fact} alone routes the same unstarted amount to staff" do
      row = cash
      facts = { "fulfillment" => { "departed_at" => Time.current.iso8601 } }
      target = fact.in?(%w[arrived_at checkin]) ? facts["fulfillment"] : facts
      target[fact] = Time.current.iso8601
      row.update!(details: row.details.merge(facts))
      with_evidence do
        item = cancel(row).cancellation_request
        assert_equal "manual", item["decision"]
        assert_equal row.paid, item["amount_cents"]
      end
    end
  end

  test "a newly reported arrangement issue blocks automatic execution" do
    row = cash
    with_evidence do
      item = cancel(row).cancellation_request
      assert_equal "auto_service", item["decision"]
      row.reload.assignment["review_reason"] = "conflict"
      row.save!
      assert_equal :manual, Refund.recheck!(row.id, item["refund_no"])
      assert_equal "exception", row.reload.cancellation_request["review_reason"]
      assert_equal 0, row.refunded
    end
  end

  test "only remaining paid amount is reserved when other refunds have succeeded" do
    row = cash
    prior = { "payment_no" => row.payment_no, "refund_no" => Payments.generate_number, "amount_cents" => 1200, "status" => "succeeded" }
    row.update!(refunded: 1200, refund_status: "partial", refund: { items: [ prior ] })
    with_evidence do
      result = cancel(row)
      assert_equal prior, result.refund_items.first
      assert_equal row.paid - 1200, result.cancellation_request["amount_cents"]
      assert_equal "manual", result.cancellation_request["decision"]
      assert_equal 1200, result.refunded
    end
  end

  test "unknown in-flight funds are not spent a second time" do
    row = cash
    prior = { "payment_no" => row.payment_no, "refund_no" => Payments.generate_number, "amount_cents" => 1000, "status" => "unknown" }
    row.update!(refund_status: "processing", refund: { items: [ prior ] })
    result = cancel(row)
    assert_equal "pending", result.cancellation["route"]
    assert_equal 1000, result.cancellation["reserved_elsewhere"]
    assert_equal [ prior ], result.refund_items
    assert_equal 0, result.refunded
    assert_nil Refund.resume!(row.id)
    result.update!(refund: { items: [ prior.merge("status" => "succeeded") ] }, refunded: 1000, refund_status: "partial")
    item = Refund.resume!(row.id)
    assert_equal row.paid - 1000, item["amount_cents"]
    assert_equal item, Refund.resume!(row.id)
    assert_equal 2, result.reload.refund_items.size
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.refund_reserved").count
  end

  test "a closed zero-cash order with expired voucher waits for actual responsibility before replacement" do
    row = booked
    coupon = Coupon.find(row.checkout["coupon_id"])
    travel_to coupon.expires_at + 10.minutes
    result = cancel(row)
    assert result.details.dig("unfulfilled", "benefits_pending")
    assert_empty Coupon.where(replacement_for_id: coupon.id)
    Flow.review!(@desk, row.id, version: result.lock_version, party: "platform", note: "平台未能按约安排")
    assert_equal "replaced", coupon.reload.state
    assert_equal 1, Coupon.where(replacement_for_id: coupon.id).count
    assert_empty result.reload.refund_items
    refute result.details.dig("unfulfilled", "benefits_pending")
  end

  test "all points and no service time restores the exact original spend once" do
    @service.update!(rules: @service.rules.merge("points" => { "cap" => 100 }))
    grant_points(@service.price)
    args = { key: "points", values: @values.merge(at: nil, service_version: @service.lock_version) }
    intake = Appointments::Intake.new(@a)
    ticket = intake.preview(**args, use_points: true).ticket
    row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@a).cover!(row.id, ticket: ticket)
    row.reload
    2.times { cancel(row) }
    assert_nil row.reload.payment_no
    assert_empty row.refund_items
    assert_equal 1, PointOperation.where(kind: "return").count
    assert_equal @service.price, Points::Book.read(@buyer).available
  end

  test "a pending cash request cannot reverse checkout benefits even through the shared ledger" do
    row = cancel(cash)
    assert_raises(Marketing::Pending) do
      Marketing::Checkout.refund!(user: @buyer, number: row.order_no, refund: row.cancellation_request["refund_no"],
        outcome: "success", cents: row.paid, responsibility: :platform)
    end
    assert_equal 0, row.reload.refunded
    assert_empty MarketingEvent.where(kind: "checkout", action: "refund")
  end

  test "invalid prior payment reference or excess amount blocks new allocation" do
    row = cash
    row.update!(refund_status: "processing", refund: { items: [ { "payment_no" => Payments.generate_number,
      "refund_no" => Payments.generate_number, "amount_cents" => row.paid + 1, "status" => "approved" } ] })
    result = cancel(row)
    assert_equal "records", result.cancellation["route"]
    assert_nil result.cancellation_request
    assert_nil Refund.resume!(row.id)
  end

  test "losing a risk source disqualifies automatic processing even without other changes" do
    row = cash
    item = with_evidence { cancel(row).cancellation_request }
    assert_equal "auto_service", item["decision"]
    assert_equal :manual, Refund.recheck!(row.id, item["refund_no"])
    assert_equal "evidence", row.reload.cancellation_request["review_reason"]
    assert_equal :manual, with_evidence { Refund.recheck!(row.id, item["refund_no"]) }
  end

  test "cash after an exception check-in revokes the round and requires review despite favorable external facts" do
    row = cash
    Appointments::Dispatch.direct!(row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: row.id, **current(row.reload), answer: :accept) }
    exception(row.reload)
    item = with_evidence { cancel(row).cancellation_request }
    assert_equal "manual", item["decision"]
    assert_equal "arrival", item["review_reason"]
    assert_empty row.reload.fulfillment
    refute Appointments::PatientOrders.facts(row).eligible
    assert_raises(Patients::Denied) { handle(row, "approve", arrived_at: Time.current) }
  end
end
