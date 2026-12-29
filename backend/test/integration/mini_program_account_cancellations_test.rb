require "test_helper"
require "active_record/testing/query_assertions"
%w[mini_program_staff_orders appointment_cash wechat_http_test wechat_pay_protocol withdrawal_account appointment_refund_channel].each do |file|
  require_relative "../support/#{file}"
end

class MiniProgramAccountCancellationsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include MiniProgramStaffOrders
  include AppointmentCash
  include WechatHttpTest
  include WechatPayProtocol
  include WithdrawalAccount
  include AppointmentRefundChannel

  setup do
    install_wechat_stubs
    prepare_staff
    @mini_program = @apps.first
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @session = Patients::Session.new(app: @program, token: @token)
    @other_headers = headers_for(token_for(UserApp.for_app(@mini_program).find_by!(user: @other)))
    @ledger = Points::Ledger.new(@buyer)
  end

  teardown { remove_wechat_stubs }

  test "an empty account only reports what was checked and never has authority to submit" do
    @capture = true
    status = read("progress")
    assert_equal({ "account_status" => "active", "request_status" => "none", "number" => nil,
      "requested_at" => nil, "reason_code" => nil, "can_submit" => false }, status)
    result = read
    assert_equal status, result["progress"]
    assert_equal "none_seen", result["screen"]
    assert_empty result["issues"]
    assert_equal [ 0 ], result["benefits"].values.uniq
    assert_equal 1000, result["funds"]["minimum_cents"]
    assert_equal [ 0 ], result["funds"].except("minimum_cents").values.uniq
    @capture = false
    assert_equal result, staff_read
    refute @buyer.reload.login_profile.key?("cancellation_request")
    assert_equal "active", @worker.reload.status
  end

  test "stored progress is read verbatim within a public projection, never inferred from the application or manual notes" do
    @capture = true
    now = 1.day.ago
    %w[pending review rejected done].each do |current|
      record_request(current, time: now)
      before = @buyer.reload.attributes
      result = read("progress")
      assert_equal [ current, "261227100001", now.utc.iso8601(3), false, "active" ],
        result.values_at("request_status", "number", "requested_at", "can_submit", "account_status")
      assert_equal current == "done" ? "status_mismatch" : current, result["reason_code"]
      report = read
      assert_equal result, report["progress"]
      assert_equal({ "pending" => "pending", "review" => "review", "rejected" => "none_seen", "done" => "review" }.fetch(current),
        report["screen"])
      assert_equal before, @buyer.reload.attributes
    end
    @capture = false
    assert_equal "none", read("progress", headers: @other_headers)["request_status"]
    assert_equal "none", staff_read("progress")["request_status"]
  end

  test "unrecognized or incomplete applications and legacy session storage are sent for review without rewriting anything" do
    [ nil, true, "done", {}, { status: "pending", no: "private" }, { status: "approved", no: "261227100003", requested_at: 1.day.ago.iso8601 },
      { status: "rejected", no: "260228100007", requested_at: "2026-02-31T12:13:14+08:00" },
      { status: "review", no: "261227100004", requested_at: 1.day.from_now.iso8601 } ].each do |bad|
      @buyer.update!(login_profile: { cancellation_request: bad })
      result = read
      assert_equal "unknown", result.dig("progress", "request_status")
      assert_nil result.dig("progress", "number")
      assert_equal "review", result["screen"]
      assert_includes codes(result), "request_unknown"
    end
    @buyer.update!(login_profile: { subscriptions: { "legacy" => { "private" => true } } })
    @identity.reload.update!(sessions: @identity.sessions.merge("legacy" => { "authorization" => "private" }))
    snapshot = @identity.reload.attributes
    assert_includes codes(read), "unknown"
    assert_equal snapshot, @identity.reload.attributes
    assert_equal "none", read("progress")["request_status"]
  end

  test "exact-empty reads, current application, account, device, logout and role revision are all enforced" do
    %w[check progress].each do |action|
      read(action, headers: {}, status: :unauthorized)
      read(action, app: @program, status: :unauthorized)
      read("#{action}?user_id=#{@other.id}", status: :bad_request)
      read(action, env: { "RAW_POST_DATA" => "{}" }, status: :bad_request)
      read(action, app: @program, headers: headers_for(@token), status: :conflict)
    end
    old = @headers
    other_token = token_for(@binding)
    response_headers = headers_for(other_token).merge(old.slice("X-Role-Version"))
    read("check", app: @program, headers: response_headers, status: :conflict)
    @headers = switch(@token, "user")
    read("progress", app: @program, headers: old, status: :conflict)
    assert_equal "none_seen", staff_read["screen"]
    @headers = switch(@token)
    read("check", app: @program, headers: old, status: :conflict)
    MiniProgramSession.new(@program, @token).revoke!
    read("check", app: @program, headers: @headers, status: :unauthorized)
    @buyer.update!(status: "disabled")
    read("progress", status: :forbidden)
    @buyer.update!(status: "active")
    read("check", status: :unauthorized)
    @mini_program.update!(status: "disabled")
    read("check", headers: @other_headers, status: :forbidden)
  end

  test "all own applications share buyer work but neither party can use this page for customer information" do
    staff_booking
    @capture = true
    buyer = read
    assert_equal "pending", buyer["screen"]
    assert_equal [ @row.order_no ], find_issue(buyer, "buyer_orders")["numbers"]
    worker = staff_read
    @capture = false
    assert_equal [ "staff_orders" ], codes(worker)
    assert_empty worker["issues"].sole["numbers"]
    refute_includes response.body, @row.order_no
    account = UserApp.for_app(@program).find_by!(user: @buyer)
    assert_equal buyer, read("check", app: @program, headers: headers_for(token_for(account)))
    assert_empty read(headers: @other_headers)["issues"]
    accept_staff_order
    @headers = switch(@token, "user")
    assert_includes codes(staff_read), "staff_orders"
    @taker.update!(status: 3)
    assert_includes codes(read("check", app: @program, headers: headers_for(token_for(@binding)))), "staff_orders"
    assert_equal "scheduled", @row.reload.status
  end

  test "a single person sees buyer and worker issues together without switching or seeing other customers" do
    staff_booking
    staff_number = @row.order_no
    appointment = @row
    patient = Patient.create!(user: @worker, name: "样本丙")
    device = MiniProgramRole::BuyerSession.new(app: @program, token: token_for(@binding), role_version: nil)
    intake = Appointments::Intake.new(device)
    attrs = @values.merge(patient_id: patient.id, service_version: @service.lock_version, patient_version: patient.lock_version,
      at: @at + 2.days, accept_coordination: true)
    purchase = intake.record!(key: "self", values: attrs)
    @capture = true
    result = staff_read
    @capture = false
    assert_equal %w[buyer_orders staff_orders], codes(result)
    assert_equal [ purchase.order_no ], find_issue(result, "buyer_orders")["numbers"]
    refute_includes response.body, staff_number
    assert_equal "pending_confirmation", appointment.reload.status
    assert_equal "coordinating", purchase.reload.status
  end

  test "free coupons and positive points require an explicit waiver, held and expired assets are handled separately" do
    voucher
    grant_points(100)
    @capture = true
    result = read
    @capture = false
    assert_equal "needs_waiver", result["screen"]
    assert_equal %w[free_coupons positive_points], codes(result)
    assert_equal [ 1, 100 ], result["benefits"].values_at("coupons", "points")
    hold = @ledger.hold!(key: "lock", source: "service", number: "hold", amount: 60, deadline: 10.minutes.from_now)
    item = voucher
    item.update!(state: "held", order_number: "261220001234")
    result = read
    assert_equal "pending", result["screen"]
    assert_equal [ 40, 60, 1 ], result["benefits"].values_at("available_points", "held_points", "held_coupons")
    assert_includes codes(result), "points_held"
    assert_includes codes(result), "coupon_held"
    assert_equal "hold", hold.reload.kind
    assert_equal "held", item.reload.state
    travel 3.days
    assert_equal 0, read["benefits"]["coupons"]
    assert_equal "held", item.reload.state
  end

  test "debt is not a zero balance and expiry never triggers a write" do
    credit = grant_points(100)
    hold = @ledger.hold!(key: "lock", source: "service", number: "hold", amount: 75, deadline: 10.minutes.from_now)
    @ledger.settle!(key: "use", hold: hold, outcome: :paid, paid_at: hold.created_at)
    @ledger.revoke!(key: "take", grant: credit, number: "return", amount: 100, remark: "虚构退回")
    @capture = true
    result = read
    @capture = false
    assert_equal "review", result["screen"]
    assert_equal [ -75, 0 ], result["benefits"].values_at("points", "available_points")
    assert_includes codes(result), "negative_points"
    @ledger.grant!(key: "expire", source: "service", number: "extra", amount: 80, days: 1, remark: "虚构补分")
    travel 2.days
    assert_equal 0, read.dig("benefits", "points")
    assert_equal 5, @buyer.reload.points
  end

  test "plan holdings follow the holder, unresolved purchase fees remain with the buyer and closed purchases are not permanent blockers" do
    pass_card(holder: @other)
    assert_empty read["issues"]
    result = read(headers: @other_headers)
    assert_equal [ 1, 1 ], result["benefits"].values_at("cards", "remaining_units")
    assert_includes codes(result), "remaining_pass"
    row = MembershipRecord.create!(user: @buyer, app: @program, number: "261221000111", kind: "purchase", state: "active",
      cents: 1300, paid: 1300, data: { title: "私密样本", price: 1300, credit: 0 })
    @capture = true
    paid = read
    @capture = false
    assert_equal 1, paid.dig("benefits", "paid_memberships")
    assert_includes codes(paid), "paid_membership"
    row.update!(state: "ended")
    assert_equal "none_seen", read["screen"]
    row.update!(state: "reconcile")
    assert_includes codes(read), "purchase_review"
  end

  test "an invalid benefit group cannot become an empty one and never hides other obligations" do
    voucher
    @buyer.update!(points: 22)
    @capture = true
    result = read
    @capture = false
    assert_equal "review", result["screen"]
    assert_includes codes(result), "benefits_unknown"
    assert_nil result.dig("benefits", "points")
    assert_equal 1, result.dig("benefits", "coupons")
    assert_equal 22, @buyer.reload.points
  end

  test "expired paid shares still need a decision while an expired free coupon does not" do
    card = pass_card
    voucher
    travel_to 1.day.after([ card.activate_by, 2.days.from_now ].max)
    result = read
    assert_equal "expired", card.reload.status
    assert_equal [ 0, 1, 1 ], result["benefits"].values_at("coupons", "cards", "remaining_units")
    assert_equal [ "remaining_pass" ], codes(result)
    assert_equal "review", result["screen"]
  end

  test "a stored success without a verified receipt is an unknown result, not a cleared refund" do
    completed_order
    item = { status: "succeeded", amount_cents: 1000, payment_no: @row.payment_no, transaction_no: @transaction,
      refund_no: Payments.generate_number }
    @row.update!(refund: { items: [ item ] }, refunded: 1000, refund_status: "partial")
    result = read
    assert_includes codes(result), "refund_review"
    assert_equal "review", result["screen"]
  end

  test "an unreturned benefit or malformed refund obligation on a cancelled order requires reconciliation" do
    staff_booking
    Appointments::Cancellation.request!(@a, @row.id, version: version, reason: "time")
    assert_equal "cancelled", @row.reload.status
    assert_equal "covered", @row.payment_status
    data = @row.details.deep_dup
    data.fetch("cancellation")["party"] = "user"
    data.fetch("unfulfilled")["benefits_pending"] = true
    @row.update!(details: data)
    assert_equal [ @row.order_no ], find_issue(read, "refund_review")["numbers"]
    data = @row.reload.details.deep_dup
    data.fetch("unfulfilled").merge!("benefits_pending" => false, "refund_due" => "private")
    @row.update!(details: data)
    result = read
    assert_includes codes(result), "order_review"
    assert_equal "review", result["screen"]
    assert_equal data, @row.reload.details
  end

  test "pending commissions, the exact threshold, one cent below it, frozen money and withdrawals do not disappear" do
    completed_order
    @capture = true
    result = staff_read
    assert_equal 24000, result.dig("funds", "pending_cents")
    assert_includes codes(result), "commission_pending"
    assert_equal :paid, Appointments::CommissionSettlement.call(@row.id)
    enable_withdrawals(limit: 5)
    assert_equal 24000, staff_read.dig("funds", "available_cents")
    first = apply_withdrawal(23000)
    boundary = staff_read
    assert_equal 1000, boundary.dig("funds", "available_cents")
    assert_includes codes(boundary), "balance"
    refute_includes codes(boundary), "low_balance"
    withdrawal_service.cancel!(first.fetch(:number))
    apply_withdrawal(23999)
    before = @worker.reload.attributes
    low = staff_read
    @capture = false
    assert_equal "review", low["screen"]
    assert_equal [ 1, 1, 23999, 23999, 1000 ],
      low["funds"].values_at("balance_cents", "available_cents", "withdrawal_cents", "frozen_cents", "minimum_cents")
    assert_equal %w[frozen low_balance withdrawal_pending], codes(low).sort
    assert_equal before, @worker.reload.attributes
    @taker.update!(status: 3)
    assert_equal low, read(app: @program, headers: headers_for(token_for(@binding)))
    assert_equal 0, read.dig("funds", "balance_cents")
  end

  test "a real refund on a completed booking blocks the buyer and pauses the worker without exposing a payment" do
    completed_order
    quote = Appointments::ServiceRefund.preview(@a, @row.id, requested_cents: 1000)
    Appointments::ServiceRefund.request!(@a, @row.id, ticket: quote.fetch("ticket"), reason: "样本退款")
    snapshot = @row.reload.attributes
    @capture = true
    buyer = read
    worker = staff_read
    @capture = false
    assert_equal [ @row.order_no ], find_issue(buyer, "refund_pending")["numbers"]
    assert_not_includes codes(buyer), "buyer_orders"
    assert_includes codes(worker), "commission_paused"
    assert_equal 24000, worker.dig("funds", "paused_cents")
    assert_equal snapshot, @row.reload.attributes
    assert_equal "requested", @row.refund_items.sole["status"]
    assert_empty Fund.all
  end

  test "failed or unknown results and unresolved complaints require review even after service completion" do
    completed_order
    entries = %w[failed unknown].map do |status|
      { "status" => status, "amount_cents" => 10, "refund_no" => Payments.generate_number, "payment_no" => @row.payment_no }
    end
    @row.update!(refund_status: "processing", refund: { items: entries },
      details: @row.details.merge("complaints" => { "submitted_at" => Time.current.iso8601, "note" => "private" }))
    @capture = true
    result = read
    @capture = false
    assert_equal "review", result["screen"]
    assert_includes codes(result), "refund_pending"
    assert_includes codes(result), "refund_review"
    assert_includes codes(result), "case_pending"
    assert_equal entries, @row.reload.refund_items
  end

  test "unknown funds are not displayed as zero and no exception text is disclosed" do
    Setting.create!(key: "withdrawal", settings: { min_cents: "private" })
    @capture = true
    result = read
    @capture = false
    assert_equal "review", result["screen"]
    assert_nil result.dig("funds", "minimum_cents")
    assert_nil result.dig("funds", "available_cents")
    assert_includes codes(result), "funds_unknown"
    assert_equal 0, @buyer.reload.balance
  end

  test "an approved but uncollected recovery remains separate from the frozen withdrawal" do
    completed_order
    assert_equal :paid, Appointments::CommissionSettlement.call(@row.id)
    enable_withdrawals
    apply_withdrawal(24000)
    book_recovery
    assert_equal 14000, Appointments::RecoveryBook.new(@row.reload).pending
    before = Fund.count
    @capture = true
    result = staff_read
    @capture = false
    assert_equal [ 0, 24000, 24000, 14000 ],
      result["funds"].values_at("available_cents", "frozen_cents", "withdrawal_cents", "recovery_cents")
    assert_includes codes(result), "recovery_due"
    assert_equal "review", result["screen"]
    assert_equal before, Fund.count
    assert_equal 14000, Appointments::RecoveryBook.new(@row.reload).pending
    refute_includes codes(read), "refund_review"
  end

  test "formal closure cannot bypass unpaid commissions, frozen withdrawals or a balance below minimum" do
    completed_order
    path = staff_path("account/cancellation/intent", @program)
    post path, headers: @headers, params: {}, as: :json
    assert_response :ok
    assert_includes codes(response.parsed_body.fetch("check")), "commission_pending"
    assert_nil response.parsed_body["confirmation"]
    assert_equal :paid, Appointments::CommissionSettlement.call(@row.id)
    enable_withdrawals(limit: 5)
    apply_withdrawal(23999)
    before = [ @worker.reload.attributes, @row.reload.attributes, Fund.count, Withdrawal.count ]
    post path, headers: @headers, params: {}, as: :json
    assert_response :ok
    view = response.parsed_body
    assert_nil view["confirmation"]
    assert_equal "support", view["next_step"]
    assert_equal %w[frozen low_balance withdrawal_pending], codes(view["check"]).sort
    assert_equal [ 1, 23999 ], view["check"]["funds"].values_at("available_cents", "frozen_cents")
    post staff_path("account/cancellation/confirm", @program), headers: @headers, as: :json, params: {
      confirmation: "a" * 64, confirm_both_roles: true, waive_free_benefits: false, code: SecureRandom.hex, coupon_ids: [], points: 0
    }
    assert_response :conflict
    assert_equal before, [ @worker.reload.attributes, @row.reload.attributes, Fund.count, Withdrawal.count ]
    refute AccountClosure.exists?(user: @worker)
  end

  private

  def record_request(status, time: 1.minute.ago)
    @buyer.update!(login_profile: { cancellation_request: { no: "261227100001", status: status, requested_at: time.iso8601(6),
      reason: "私密样本", internal: "private" }, subscriptions: { "test" => {} } })
  end

  def read(action = "check", app: @mini_program, headers: @buyer_headers, status: :ok, env: {})
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      get staff_path("account/cancellation/#{action}", app), headers: headers, env: env
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/private|SPECIMEN|TEST-ONLY|样本|authorization|ticket|openid|\bsessions?\b|user_id|app_id|identity|payment_no|refund_no|taker_id|worker_id|attempt_no|mobile|phone|contact|patient|credential|登录凭据|subscriptions|role_version|transaction_no|account_number|虚构收款人|62229999/, response.body)
    return unless status == :ok
    result = response.parsed_body
    status = action == "progress" ? result : result.fetch("progress")
    assert_equal %w[account_status can_submit number reason_code request_status requested_at], status.keys.sort
    assert_equal false, status["can_submit"]
    assert_equal "active", status["account_status"]
    unless action == "progress"
      assert_equal %w[benefits funds issues progress screen], result.keys.sort
      result["issues"].each { |issue| assert_equal %w[code count level numbers], issue.keys.sort }
    end
    result
  end

  def staff_read(action = "check") = read(action, headers: @headers, app: @program)
  def codes(result) = result.fetch("issues").pluck("code")
  def find_issue(result, code) = result["issues"].find { |entry| entry["code"] == code } || flunk("missing #{code}")

  def channel_item = @row.reload.refund_items.find { |r| r["refund_no"] == @number }

  # Prepare the existing test channel's verified receipt before the GET.
  def book_recovery
    supervisor = create_authorized_admin!(username: "exit_operator", role: "operator")
    @version, @reference, @sent, @amount = "v3", "500000000000000000001", 0, 1000
    quote = Appointments::ServiceRefund.preview(@a, @row.id, requested_cents: @amount)
    @number = Appointments::ServiceRefund.request!(@a, @row.id, ticket: quote["ticket"], reason: "虚构样本")["refund_no"]
    terms = { number: @number, changes: { "party" => "taker", "commission" => "100" } }
    review = Appointments::ServiceRefundReview.preview(@desk, @row.id, **terms)
    Appointments::ServiceRefundReview.decide!(@desk, @row.id, ticket: review.ticket, **terms, note: "虚构样本")
    @runner = Appointments::ServiceRefundExecution.new(@row.id, refund_no: @number, http: HttpConnection)
    send_once
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
    args = { row_id: @row.id, reason: "虚构复核", checked: "1" }
    Appointments::CommissionRecovery.call(@desk, @row.id, **args, version: version, action: "proposed", reference: @number, amount: "100")
    reference = Appointments::RecoveryBook.new(@row.reload).proposal.fetch("sequence").to_s
    Appointments::CommissionRecovery.call(supervisor, @row.id, **args, version: version, action: "approved", reference: reference)
  end

  def completed_order
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 0 })
    @identity.update!(last_sign_in_at: Time.current)
    @service.update!(price: 30000)
    @values.merge!(patient_version: @patient.lock_version, service_version: @service.lock_version)
    @pay = Appointments::Payment.new(@a)
    @intake = Appointments::Intake.new(@a)
    @transaction = "420000000000000000001"
    @row = submit
    start(@row)
    notify(@row, data(@row))
    assert_response :success
    Appointments::Dispatch.direct!(@row.id)
    @row.reload
    accept_staff_order
    travel_to @at + 1.minute
    staff_request("#{assignment}/arrival", { version: version, note: "样本到场", location: nil, missing: %w[location photo],
      reason: "定位失败并禁拍", place: "示例服务台" })
    Appointments::Fulfillment.handle!(@desk, @row.id, version: version, operation: "approve", checks: %w[arrival],
      note: "虚构到场核实", arrived_at: Time.zone.iso8601(@row.fulfillment["submitted_at"]))
    code = Appointments::Fulfillment.code(@a, @row.id, version: version, arrived: true)
    staff_request("#{assignment}/start", { version: version, code: code })
    travel 61.minutes
    staff_request("#{assignment}/completion", { version: version, feedback: nil })
    Appointments::Completion.confirm!(@a, @row.id, version: version)
    assert_equal "completed", @row.reload.status
  end
end
