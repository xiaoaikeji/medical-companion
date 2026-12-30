require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel withdrawal_account].each { |name| require_relative "../support/#{name}" }

class AppointmentRecoveryTest < ActionDispatch::IntegrationTest
  include AppointmentService
  include AppointmentRefundChannel
  include WithdrawalAccount

  Flow = Appointments::CommissionRecovery
  Book = Appointments::RecoveryBook

  setup do
    @supervisor = create_authorized_admin!(username: "income_admin", role: "operator")
    @service.update!(price: 12500)
    @values[:service_version] = @service.lock_version
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 0 })
    @version, @reference, @sent = "v3", "500000000000000000001", 0
  end

  test "a withdrawal release is posted in full before approved recoveries and rolls back with their audit" do
    a, b = disputes
    approve(b)
    approve(a)
    number = Withdrawal.sole.withdrawal_no
    fail_log("debited") { withdrawal_service.cancel!(number) }
    assert Withdrawal.sole.pending?
    assert_equal [ 0, 20000 ], wallet
    result = withdrawal_service.cancel!(number)
    assert_equal [ [ 3, nil, 20000, -20000 ], [ 5, a.id, -8000, 0 ], [ 5, b.id, -6000, 0 ] ],
      Fund.order(:id).last(3).map { |f| f.values_at(:kind, :order_id, :amount, :frozen_change) }
    assert_equal [ 6000, 0 ], wallet
    assert_no_difference("Fund.count") { assert_equal result, withdrawal_service.cancel!(number) }
    sign_in @supervisor
    get admins_withdrawals_path(record: Withdrawal.sole.id)
    assert_response :success
    assert_select "#withdrawal-detail .timeline-event", 4
    assert_select "#withdrawal-detail .timeline-event:last-child", text: /本笔后可用 60 元/
    [ a, b ].each do |order|
      assert_select "a[href=?]", admins_commissions_path(income: "recovery", q: order.order_no)
    end
  end

  %w[reject failed].each do |outcome|
    test "withdrawal #{outcome} releases first and collects approved debts once" do
      a, b = disputes
      approve(b)
      approve(a)
      row = Withdrawal.sole
      service = Withdrawals::Handling.new(@supervisor, row.id)
      args = { checked: "1" }
      if outcome == "failed"
        ticket = Withdrawals::Handling.ticket(row, @supervisor)
        service.call(args.merge(decision: "approve", ticket: ticket, stamp: service.verify!(ticket)[:stamp]))
        service.call(args.merge(decision: "start", ticket: Withdrawals::Handling.ticket(row.reload, @supervisor)))
      end
      args.merge!(decision: outcome, ticket: Withdrawals::Handling.ticket(row.reload, @supervisor),
        reason: "核对收款信息不符，已确认未转出", confirmed_failure: "1")
      fail_log("debited") { service.call(args) }
      assert_equal [ 0, 20000 ], wallet
      assert_equal(outcome == "failed" ? 5 : 0, row.reload.status)
      assert_equal :recorded, service.call(args)
      assert_equal :replayed, service.call(args)
      assert_equal [ [ 3, nil, 20000, -20000 ], [ 5, a.id, -8000, 0 ], [ 5, b.id, -6000, 0 ] ],
        Fund.order(:id).last(3).map { |entry| entry.values_at(:kind, :order_id, :amount, :frozen_change) }
      assert_equal [ 6000, 0 ], wallet
    end
  end

  test "first dispute takes priority even when the second is approved first and the trigger is replayed" do
    a, b = disputes
    approve(b)
    approve(a)
    assert_equal [ 8000, 6000 ], [ a, b ].map { |row| Book.new(row.reload).pending }
    credit = earn
    assert_equal [ [ credit.id, 10000 ], [ a.id, -8000 ], [ b.id, -2000 ] ], Fund.order(:id).last(3).map { |f| [ f.order_id, f.amount ] }
    assert_no_difference("Fund.count") { Appointments::CommissionSettlement.call(credit.id) }
    assert_equal 4000, Book.new(b.reload).pending
    assert_equal [ 0, 20000 ], wallet
    earn
    assert_equal [ 10000, -4000 ], Fund.order(:id).last(2).map(&:amount)
    assert_equal [ 6000, 20000 ], wallet
    assert_equal 0, Book.new(b.reload).pending
  end

  test "an earlier unapproved proposal never reserves funds or reallocates a completed debit" do
    a, b = disputes
    approve(b)
    earn
    assert_equal [ 4000, 20000 ], wallet
    assert_equal [ -6000 ], debits(b)
    approve(a)
    assert_equal [ -4000 ], debits(a)
    assert_equal [ -6000 ], debits(b)
    assert_equal 4000, Book.new(a.reload).pending
    assert_equal [ 0, 20000 ], wallet
  end

  test "a paid refund is a suggestion only, approval and correction stay linked to the original credit" do
    row = earn
    refund(row, "20")
    assert_equal [ 10000, 0 ], wallet
    original = row.details["commission"].deep_dup
    suggest_recovery(row, "20")
    assert_raises(Patients::Denied) { approve(row, admin: @desk) }
    previous = row.lock_version
    @taker.update_column(:user_id, @other.id)
    approve(row)
    assert_raises(Catalog::Error) { perform_action(row, "approved", "1", version: previous) }
    assert_equal [ 2000, 0 ], wallet
    debit = Fund.where(kind: Fund::RECOVERY).sole
    assert_raises(Patients::Denied) { correct(row, debit, "30", admin: @desk) }
    assert_raises(Catalog::Error) { correct(row, debit, "80.01") }
    previous = row.reload.lock_version
    correct(row, debit, "30")
    assert_raises(Catalog::Error) { perform_action(row, "corrected", debit.id.to_s, "30", version: previous) }
    assert_raises(Catalog::Error) { correct(row, debit, "50.01") }
    assert_equal [ 5000, 0 ], wallet
    book = Book.new(row.reload)
    assert_equal [ 5000, 5000, 0 ], [ book.approved, book.net, book.pending ]
    assert_equal [ 10000, -8000, 3000 ], Fund.order(:id).pluck(:amount)
    assert_equal debit.id, Fund.last.original_fund_id
    assert_equal original, row.details["commission"]
    assert_equal 0, @other.reload.balance
    assert_raises(Catalog::Error) { suggest_recovery(row, "20") }
    assert_no_difference("Fund.count") { Appointments::CommissionSettlement.call(row.id) }
    refute_includes Log.where(target_type: "Order", target_id: row.id).pluck(:details).to_json, "核对原始记录"
    refute row.update(details: row.details.except("recovery_events"))
  end

  test "paid overtime keeps its own refund, dispute, recovery and reversal" do
    segment = earn(extra: true)
    refund(segment, "20")
    suggest_recovery(segment, "20")
    approve(segment)
    assert_equal [ -3000 ], debits(segment)
    assert_empty Fund.where(order_id: segment.parent_order_id)
    correct(segment, Fund.last, "10")
    assert_equal [ 3000, 0 ], wallet
    assert_equal 2000, Book.new(segment.reload).net
  end

  test "another refund increases cumulative liability only by its difference" do
    row = earn
    refund(row, "60")
    suggest_recovery(row, "60")
    approve(row)
    travel 1.minute
    refund(row, "40")
    suggest_recovery(row, "40")
    approve(row)
    assert_equal [ -4000, -2000 ], debits(row)
    assert_equal [ 4000, 0 ], wallet
    assert_equal 6000, Book.new(row.reload).approved
  end

  test "an unknown responsibility, missing evidence or changed original dispute cannot authorize a debit" do
    row = earn
    refund(row, "20", party: "unknown")
    assert_raises(Catalog::Error) { suggest_recovery(row, "20") }
    refund(row, "20")
    suggest_recovery(row, "20")
    Log.where(action: "appointment.service_refund", target_id: row.id).delete_all
    assert_raises(Catalog::Error) { approve(row) }
    assert_empty debits(row)
    assert_equal [ 10000, 0 ], wallet
  end

  test "audit failures roll back approvals and debits as well as corrections" do
    row = earn
    refund(row, "20")
    suggest_recovery(row, "20")
    fail_log("debited") { approve(row) }
    assert_equal 0, Book.new(row.reload).approved
    assert_equal [ 10000, 0 ], wallet
    approve(row)
    debit = Fund.last
    fail_log("corrected") { correct(row, debit, "30") }
    assert_equal [ 2000, 0 ], wallet
    assert_equal 8000, Book.new(row.reload).net
    assert_empty Fund.where(kind: Fund::CORRECTION)
  end

  test "a full compensation credit posts before pending recoveries and a failed debit log rolls back both" do
    row = earn
    historical_hold(8000)
    refund(row, "0")
    suggest_recovery(row, "0")
    approve(row)
    @at = Date.tomorrow.in_time_zone.change(hour: 9)
    other = booked(key: "travel")
    travel_to @at
    other = Appointments::Cancellation.request!(@a, other.id, version: other.lock_version, reason: "time")
    as_worker do
      Appointments::Compensation.request!(@session, other.id, attempt: other.assignment["attempt_no"], departed_at: @at - 15.minutes,
        journey: "乘坐公交", reason: "已出发", photos: [ fixture_file_upload("cover.jpg", "image/jpeg") ])
    end
    approve_travel = lambda do
      Appointments::CompensationReview.call(@desk, other.id, version: other.reload.lock_version, decision: "approved",
        amount: "100", reason: "核对交通费", checked: "1")
    end
    fail_log("debited") { approve_travel.call }
    assert_equal "pending", other.reload.compensation["status"]
    assert_equal [ 0, 8000 ], wallet
    approve_travel.call
    assert_equal [ [ 6, other.id, 10000, 10000 ], [ 5, row.id, -8000, 2000 ] ],
      Fund.order(:id).last(2).map { |fund| fund.values_at(:kind, :order_id, :amount, :balance) }
    assert_equal [ 2000, 8000 ], wallet
    assert_equal 0, Book.new(row.reload).pending
  end

  test "a correction reduces A and pays B in the same transaction without reallocating the original debits" do
    a, b = disputes
    approve(b)
    approve(a)
    earn
    debit = Fund.find_by!(kind: Fund::RECOVERY, order_id: a.id)
    assert_equal 4000, Book.new(b.reload).pending
    fail_log("debited") { correct(a, debit, "10") }
    assert_equal 8000, Book.new(a.reload).approved
    assert_equal 4000, Book.new(b.reload).pending
    assert_equal [ 0, 20000 ], wallet
    previous = a.lock_version
    correct(a, debit, "10")
    assert_equal [ [ 7, a.id, 1000, 1000 ], [ 5, b.id, -1000, 0 ] ],
      Fund.order(:id).last(2).map { |f| f.values_at(:kind, :order_id, :amount, :balance) }
    assert_no_difference("Fund.count") do
      assert_raises(Catalog::Error) { perform_action(a, "corrected", debit.id.to_s, "10", version: previous) }
    end
    assert_equal [ -8000 ], debits(a)
    assert_equal [ -2000, -1000 ], debits(b)
    assert_equal [ 7000, 7000, 0 ], Book.new(a.reload).then { |book| [ book.approved, book.net, book.pending ] }
    assert_equal 3000, Book.new(b.reload).pending
    assert_equal [ 0, 20000 ], wallet
  end

  test "same-time disputes follow the original request log, not order id or approval order" do
    older = earn
    later = earn
    historical_hold(20000)
    refund(later, "20")
    suggest_recovery(later, "20")
    refund(older, "40")
    suggest_recovery(older, "40")
    assert_equal later.refund_items.last["requested_at"], older.refund_items.last["requested_at"]
    approve(older)
    approve(later)
    earn
    assert_equal [ -8000 ], debits(later)
    assert_equal [ -2000 ], debits(older)
  end

  test "order submissions, separate grants, scoped finance, log and receipt links" do
    row = earn
    refund(row, "20")
    sign_in @desk
    get admins_order_path(row)
    assert_response :ok
    assert_select "#recovery-#{row.id}", text: /提交追回依据/
    assert_select "[id^='recovery-#{row.id}-proposed-'] .admin-detail-field.g-col-md-6 dt", text: "原到账"
    assert_select "#commission-#{row.id}.card > .card-header", text: /本单佣金/
    assert_select "#recovery-#{row.id}.card > .card-header", text: /佣金追回/
    assert_select "#completion #recovery-#{row.id}", count: 0
    path = recovery_review_admins_order_path(row, page: 3, payment_status: "paid")
    fields = { row_id: row.id, version: row.lock_version, decision: "proposed", amount: "20",
      reference: @number, reason: "核对原始记录与责任", checked: "1" }
    post path, params: { recovery_review: fields.merge(user_id: @other.id) }
    assert_response :bad_request
    post path, params: { recovery_review: fields.merge(amount: "100.00") }
    assert_response :unprocessable_content
    assert_select "[data-reopen] textarea", text: fields[:reason]
    post path, params: { recovery_review: fields }
    assert_redirected_to admins_order_path(row, page: 3, payment_status: "paid", anchor: "recovery-#{row.id}")
    follow_redirect!
    assert_select "#recovery-#{row.id}", text: /待核准/
    %w[争议始于 应保留 拟新增追回].each { |label| assert_select "#recovery-#{row.id} .card-body dt", text: label }
    assert_select "#recovery-#{row.id} .timeline dt", text: "办理依据"
    assert_select "[data-bs-target*='-approved-']", count: 0
    approval = fields.except(:amount).merge(version: row.reload.lock_version, decision: "approved", reference: "1")
    post path, params: { recovery_review: approval }
    assert_response :forbidden
    get admins_commissions_path(income: "recovery")
    assert_response :forbidden
    sign_out @desk
    sign_in @supervisor
    get admins_commissions_path(recovery: "review")
    assert_response :ok
    assert_select "tbody tr", count: 1
    get admins_order_path(row)
    assert_select "#recovery-#{row.id} select[data-enhanced-select=single]"
    post path, params: { recovery_review: approval }
    assert_response :redirect
    debit = Fund.last
    assert_equal Fund::RECOVERY, debit.kind
    get admins_commissions_path(income: "recovery", q: row.order_no, app_id: row.app_id, date_range: Date.current.iso8601)
    assert_response :success
    assert_select "#movement-#{debit.id}", text: /-80 元/
    assert_select "a[href=?]", admins_order_path(row, anchor: "recovery-#{row.id}")
    refute_includes response.body, fields[:reason]
    post path, params: { recovery_review: fields.merge(version: row.reload.lock_version, reference: debit.id, amount: "30", decision: "corrected") }
    assert_response :redirect
    audit = Log.find_by!(action: "appointment.commission_corrected", target_id: row.id)
    get admins_operation_log_path(audit)
    assert_response :success
    assert_includes response.body, "30 元"
    refute_includes response.body, fields[:reason]
    get admins_user_path(@worker)
    assert_select "a[href*='income=recovery'][href*='payee_id=']"
    get admins_taker_path(@taker)
    assert_select "a[href*='income=recovery'][href*='taker_id=']"
    get admins_commissions_path(income: "recovery", payee_id: @worker.id, kind: 7)
    assert_select "tbody tr", count: 1
    assert_select "#movement-#{Fund.last.id}", text: /50 元/
    get admins_commissions_path(income: "recovery", taker_id: @taker.id)
    assert_select "tbody tr", count: 2
    get admins_commissions_path(recovery: "open")
    assert_select "tbody tr", count: 0
    grant = Setting.find_by!(key: "admin_user_access:#{@supervisor.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @buyer.id ]))
    get admins_commissions_path(income: "recovery")
    assert_select "tbody tr", count: 0
    post path, params: { recovery_review: fields.merge(version: row.reload.lock_version, reference: debit.id, amount: "10", decision: "corrected") }
    assert_response :forbidden
    get admins_commissions_path(income: "recovery", payee_id: @worker.id)
    assert_response :not_found
    get admins_operation_log_path(audit)
    assert_response :not_found
    assert_equal [ 5000, 0 ], wallet
  end

  test "approver and correction rights are independent of read grants, including after a role change" do
    row = earn
    refund(row, "20")
    suggest_recovery(row, "20")
    @supervisor.update!(role: "customer_service")
    assert_raises(Patients::Denied) { approve(row) }
    @supervisor.update!(role: "operator")
    perform_action(row, "rejected", "1")
    assert_empty debits(row)
    suggest_recovery(row, "20")
    approve(row)
    @supervisor.update!(enabled: false)
    assert_raises(Patients::Denied) { correct(row, Fund.last, "5") }
    assert_equal [ 2000, 0 ], wallet
  end

  test "after a partial recovery only the new difference is approved and later credits satisfy both lots once" do
    @service.update!(price: 30000)
    @values[:service_version] = @service.lock_version
    row = earn
    historical_hold(22000)
    refund(row, "200")
    suggest_recovery(row, "200")
    approve(row)
    assert_equal [ 4000, 2000, 2000 ], Book.new(row.reload).then { |b| [ b.approved, b.net, b.pending ] }
    refund(row, "180")
    suggest_recovery(row, "180")
    assert_equal 2000, Book.new(row.reload).proposal.fetch("amount")
    approve(row)
    assert_equal [ 6000, 2000, 4000 ], Book.new(row.reload).then { |b| [ b.approved, b.net, b.pending ] }
    earn
    assert_equal [ -2000, -4000 ], debits(row)
    assert_equal({ "2" => 2000, "4" => 2000 }, Fund.last.recovery_parts)
    assert_equal [ 20000, 22000 ], wallet
  end

  test "a verified replacement keeps the original buyer dispute and ignores older unrelated records" do
    row = earn
    refund(row, "100", party: "user")
    travel 2.minutes
    refund(row, "20", closed: true)
    original = channel_item
    travel 5.minutes
    Appointments::ServiceRefundExecution.follow_up!(@desk, row.id, version: row.lock_version, refund_no: @number, action: "service_reapply")
    successor = row.reload.service_refunds.last
    refund(row, "20", reapply: successor["refund_no"])
    suggest_recovery(row, "20")
    proposal = Book.new(row.reload).proposal
    assert_equal original["refund_no"], proposal["first_no"]
    assert_equal original["requested_at"], proposal["disputed_at"]
    refute_equal row.service_refunds.first["requested_at"], proposal["disputed_at"]
    approve(row)
    assert_equal [ -8000 ], debits(row)
  end

  test "a foreign debit or missing original receipt cannot be corrected and mismatched balances stop the transaction" do
    a = earn
    refund(a, "20")
    suggest_recovery(a, "20")
    approve(a)
    debit = Fund.last
    b = earn
    assert_raises(Patients::Denied) { correct(b, debit, "5") }
    User.where(id: @worker.id).update_all(balance: 1)
    assert_raises(Catalog::Error) { correct(a, debit, "5") }
    User.where(id: @worker.id).update_all(balance: 12000)
    Log.where(target_id: a.id, action: "appointment.commission_paid").delete_all
    assert_raises(Catalog::Error) { correct(a, debit, "5") }
    assert_empty Fund.where(kind: Fund::CORRECTION)
  end

  test "only explicitly verified complaints on the refunded segment can move its dispute start" do
    segment = earn(extra: true)
    parent = Order.find(segment.parent_order_id)
    cases = Appointments::Complaint
    claims = [ parent.id, segment.id, segment.id ].map do |id|
      travel 1.minute
      cases.request!(@a, parent.id, version: parent.reload.lock_version, key: SecureRandom.hex(6),
        type: "收费问题", description: "核对加时服务", row_ids: [ id ])
    end
    travel 1.minute
    link = lambda do |claim, number|
      cases.handle!(@desk, parent.id, no: claim["no"], version: claim["version"], order_version: parent.reload.lock_version,
        step: "close", reply: "已核对加时服务", next_step: nil, checked: "1", internal_note: "核对实际履行和本段退款", refund_no: number)
    end
    refund(segment, "10") do |number|
      assert_raises(Catalog::Error) { link.call(claims.first, number) }
      assert_no_difference("Fund.count") do
        link.call(claims.last, number)
        link.call(claims.second, number)
      end
    end
    assert_no_difference("Fund.count") { suggest_recovery(segment.reload, "10") }
    receipt = Log.find_by!(target_type: "Order", target_id: parent.id, action: "appointment.complaint_submitted", actor_id: @buyer.id,
      id: parent.reload.details.dig("complaints", claims.second["no"], "event_id"))
    proposal = Book.new(segment.reload).proposal
    assert_equal [ claims.second["no"], claims.second["submitted_at"], receipt.id ],
      proposal.values_at("complaint_no", "disputed_at", "event_id")
    approve(segment)
    assert_equal [ -4000 ], debits(segment)
  end

  private

  def fail_log(action)
    original = Log.method(:record!)
    Log.define_singleton_method(:record!) do |**attrs|
      raise "audit failed" if attrs[:action] == "appointment.commission_#{action}"
      original.call(**attrs)
    end
    assert_raises(RuntimeError) { yield }
  ensure
    Log.define_singleton_method(:record!, original)
  end

  def earn(extra: false, credit: true)
    @at = Date.tomorrow.in_time_zone.change(hour: 9)
    @row = submit(key: SecureRandom.hex(6), at: @at)
    @transaction = @latest_transaction = (@latest_transaction || @transaction).next
    start(@row, setup: !@configured)
    @configured = true
    notify(@row, data(@row))
    assert_response :success
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    begin_service
    if extra
      segment = settle(reserve, setup: false)
      @latest_transaction = @transaction
      travel_to segment.scheduled_at
      enter(segment)
      travel 1.hour
      finish(segment)
    else
      travel_to @at + 5.hours
    end
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Appointments::Completion.confirm!(@a, @row.id, version: version)
    result = segment || @row
    assert_equal :paid, Appointments::CommissionSettlement.call(result.id) if credit
    result.reload
  end

  def refund(row, retain, party: "taker", closed: false, reapply: nil)
    @row = row
    @reference = @reference.next
    @transaction = row.payment.fetch("transaction_no")
    extra = row.supplement?
    owner = extra ? row.parent_order_id : row.id
    options = extra ? { segment: row.id } : {}
    intake = extra ? Appointments::OvertimeRefund : Appointments::ServiceRefund
    review = extra ? Appointments::OvertimeRefundReview : Appointments::ServiceRefundReview
    execution = extra ? Appointments::OvertimeRefundExecution : Appointments::ServiceRefundExecution
    @amount = 1000
    @number = reapply || begin
      quote = intake.preview(@a, owner, **options, requested_cents: @amount)
      intake.request!(@b, owner, **options, ticket: quote["ticket"], reason: "请核对履行情况")["refund_no"]
    end
    yield @number if block_given?
    edits = { "party" => party, "commission" => retain }.compact
    review_args = options.merge(number: @number, changes: edits)
    quote = review.preview(@desk, owner, **review_args)
    review.decide!(@desk, owner, ticket: quote.ticket, **review_args, note: "经双方确认实际情况")
    @runner = execution.new(owner, refund_no: @number, **options, http: HttpConnection)
    send_once
    if closed
      notice(receipt("CLOSED"))
      assert_response :success
      assert_equal "failed", channel_item["status"]
      return @number
    end
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
    @number
  end

  def channel_item = @row.reload.refund_items.find { |r| r["refund_no"] == @number }
  def wallet = @worker.reload.values_at(:balance, :frozen_balance)
  def debits(row) = Fund.where(order: row, kind: Fund::RECOVERY).order(:id).pluck(:amount)

  def perform_action(row, action, reference, amount = nil, admin: @supervisor, version: row.reload.lock_version)
    Flow.call(admin, row.supplement? ? row.parent_order_id : row.id, row_id: row.id, version: version, action: action,
      reference: reference, amount: amount, checked: "1", reason: "核对原始记录与责任")
  end

  def suggest_recovery(row, amount)
    perform_action(row, "proposed", row.refund_items.last.fetch("refund_no"), amount, admin: @desk)
  end

  def approve(row, admin: @supervisor)
    perform_action(row, "approved", Book.new(row.reload).proposal.fetch("sequence").to_s, admin: admin)
  end

  def correct(row, debit, amount, admin: @supervisor)
    perform_action(row, "corrected", debit.id.to_s, amount, admin: admin)
  end

  def disputes
    a = earn
    refund(a, "20")
    suggest_recovery(a, "20")
    b = earn
    refund(b, "40")
    suggest_recovery(b, "40")
    historical_hold(20000)
    [ a, b ]
  end

  def historical_hold(cents)
    enable_withdrawals
    apply_withdrawal(cents)
  end
end
