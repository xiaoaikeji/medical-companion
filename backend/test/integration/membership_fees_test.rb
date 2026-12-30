require "test_helper"
require_relative "../support/receipt_task_checks"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class MembershipFeesTest < ActionDispatch::IntegrationTest
  include ReceiptTaskChecks
  include AppointmentService
  include AppointmentRefundChannel
  Request = MembershipFees::Request
  Review = MembershipFees::Review
  Purchase = MembershipFees::Purchase

  test "configured refund requires the original merchant before committing the dispatch" do
    buy
    apply("retain", 900)
    approve
    configured_runner
    profile = Setting.find_by!(key: "wechat_pay_profile:#{@row.payment.fetch('config_ref')}")
    profile.destroy! # Only this generated test merchant profile is absent.
    assert_raises(WechatPaySettings::Invalid) { @runner.run! }
    assert_equal 0, @sent
    assert_nil channel_item["attempted"]
    assert_equal "blocked", channel_item["issue"]
    assert_equal 0, @row.refunded
  end

  test "configured refund keeps the approved v2 fee and original client certificate" do
    buy(version: "v2")
    apply("retain", 900)
    approve
    configured_runner
    success
    assert_equal 900, @row.reload.refunded
    assert_equal 1, @sent
  end

  test "configured refund sends one approved membership fees then only queries the original" do
    buy
    apply("retain", 900)
    approve
    verify_configured_refund
  end

  test "configured refund refuses contradictory dispatch history and an unverified payment" do
    buy
    apply("retain", 900)
    approve
    configured_runner
    original = @row.reload.refund.deep_dup
    @row.refund_items.first["submitted_at"] = Time.current.iso8601(6)
    @row.save!
    before = @row.reload.refund.deep_dup
    2.times { assert_raises(Payments::DeliveryError) { @runner.run! } }
    assert_equal before, @row.reload.refund
    assert_nil channel_item["attempted"]
    assert_equal 0, @sent
    assert_equal 0, @row.refunded
    @row.update!(refund: original, payment: @row.payment.merge("issue" => "invalid"))
    assert_raises(Catalog::Error) { @runner.run! }
    assert_nil channel_item["attempted"]
    assert_equal 0, @sent
    assert_equal 0, @row.refunded
  end

  test "configured refund never sends under an uncommitted approval, even with known credentials" do
    buy
    apply("retain", 900)
    approve
    configured_runner
    ApplicationRecord.transaction(requires_new: true) do
      assert_raises(Payments::DeliveryError) { @runner.run! }
    end
    assert_nil channel_item["attempted"]
    assert_equal 0, @sent
    assert_equal 0, @row.refunded
  end

  setup do
    @sent = 0
    @reference = "500000000000000000011"
    @admin = create_authorized_admin!(username: "fee_admin", role: "super_admin")
    @checkout = MembershipFees::Checkout.new(@a, http: HttpConnection)
    publish
    generate_payment_keys
  end

  def publish(mode: "difference", price: 19_900)
    levels = %w[silver gold diamond].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[银卡 金卡 钻石][i], "enabled" => true, "rank" => i + 1,
        "auto" => true, "count" => i + 1, "amount" => (i + 1) * 5000,
        "plan" => "plan-#{code}", "price" => [ 3900, 9900, price ][i] }
    end
    Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version,
      basis: Memberships.policy.default_basis, mode: mode, levels: levels, reason: "调整")
  end

  def account = Memberships::Account.read(@buyer)
  def channel_item = @row.reload.refund_items.find { |r| r["refund_no"] == @number }

  def buy(code = "silver", due = 3900, version: "v3", pay: true)
    @version = version
    @offer = Purchase.quote(@a, code)
    assert_equal due, @offer["due"]
    @row = Purchase.confirm!(@a, ticket: @offer["ticket"])
    assert_equal @row, Purchase.confirm!(@a, ticket: @offer["ticket"])
    return @row if due.zero?
    configure(version) unless @configured
    @configured = true
    @transaction = @transaction.next
    stub_wechat(version, :post, version == "v2" ? "/pay/unifiedorder" : "/v3/pay/transactions/jsapi") do
      { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay" }
    end
    @checkout.checkout!(@row.id, client_ip: "127.0.0.1")
    travel 2.seconds
    @row.reload
    if pay
      notify(@row, data(@row))
      assert_response :success
      assert_equal "active", @row.reload.state
    end
    @row
  end

  def apply(intent = "end", cents = nil)
    @preview = Request.preview(@a, @row.id, intent: intent, requested_cents: cents)
    @params = { ticket: @preview.fetch("ticket"), reason: "个人计划有变" }
    @number = Request.request!(@a, @row.id, **@params).fetch("refund_no")
    assert_equal @number, Request.request!(@a, @row.id, **@params)["refund_no"]
  end

  def approve(changes = {}, decision: "approve")
    options = { number: @number, decision: decision, changes: changes }
    @quote = Review.preview(@desk, @row.id, **options)
    Review.decide!(@desk, @row.id, ticket: @quote.ticket, note: "已核对购买人与原资格", **options)
    return unless decision == "approve" && @row.paid.positive?
    @reference = @reference.next
    @amount = channel_item["amount_cents"]
    @runner = MembershipFees::Execution.new(@row.id, refund_no: @number, http: HttpConnection)
  end

  def success
    send_once
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
    assert_empty channel_item["follow_up"]
  end

  test "the fee task opens the selected purchase only and preserves filters through the review" do
    buy
    apply
    sign_in @desk
    filters = { desk: "aftercare", issue: "fee", app_id: @row.app_id, q: @number }
    get admins_tasks_path(filters)
    assert_select "tbody tr", count: 1
    link = css_select("tbody a").first["href"]
    assert_equal "fee-refund-#{@number}", URI(link).fragment
    get link
    assert_response :ok
    assert_select "section.card#fee-refund-#{@number} > .card-header .badge.bg-yellow-lt", text: "待人工审核"
    assert_select "#fee-#{@row.id} #fee-refund-#{@number}", count: 0
    assert_select "#fee-#{@row.id} .card-body", text: /#{@buyer.user_no}.*当前等级/m do
      assert_select ".avatar-lg", count: 1
    end
    assert_select "#gift-level, #membership-transactions", count: 0
    get admins_user_membership_path(@buyer, **filters, fee_id: @row.id, review_number: @number, review_decision: "approve")
    assert_select "#service-review"
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    approve
    get admins_tasks_path(filters)
    assert_select "tbody tr", count: 0
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.last.id ]))
    get link
    assert_response :not_found
  end

  test "retaining only positive net fees, ending the same tier and replaying results" do
    publish(price: 200000)
    buy("diamond", 200000)
    apply("retain", 195000)
    approve
    success
    assert_equal "diamond", account.current["level"]
    assert_equal 5000, @row.net
    assert_equal 5000, channel_item.dig("review", "after_credit")
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal 1, account.events.where(action: "refund").count
    apply("retain", 5000)
    assert_raises(Catalog::Error) { approve }
    approve({ "intent" => "end" })
    success
    assert_equal "basic", account.current["level"]
    assert_equal 200000, @row.refunded
  end

  test "carry only effective credit from the current paid source and restore it once" do
    first = buy
    second = buy("gold", 6000)
    buy("diamond", 10000)
    assert_equal 9900, @row.data["credit"]
    assert_raises(Catalog::Error) { Request.preview(@a, first.id, intent: "end") }
    assert_raises(Catalog::Error) { Request.preview(@a, second.id, intent: "end") }
    apply
    approve
    success
    assert_equal second.number, account.current["purchase"]
    assert_equal 10000, Purchase.quote(@a, "diamond")["due"]
    assert_equal({ "amount" => 0, "count" => 0 }, account.progress)
  end

  test "ending a partially refunded source and completing the balance later" do
    publish(price: 200000)
    buy("diamond", 200000, version: "v2")
    apply("end", 195000)
    approve
    success
    assert_equal "basic", account.current["level"]
    assert_equal "ended", @row.state
    apply("balance")
    approve
    assert_equal 5000, @amount
    success
    assert_equal 200000, @row.refunded
    assert_equal 1, account.events.where(action: "refund").where.not(qualification: nil).count
  end

  test "fee review distinguishes no requested amount from zero and reopens invalid edits without approval" do
    buy
    apply
    sign_in @desk
    args = { fee_id: @row.id, review_number: @number, review_decision: "approve" }
    get admins_user_membership_path(@buyer, **args)
    assert_select "section.card .avatar-lg", count: 1
    assert_select "#fee-#{@row.id} .avatar-lg", count: 0
    assert_select "#service-review [data-panel='1'] strong", text: "未填写"
    assert_select "#service_review_amount[data-requested-cents], #service-review [data-over-request]", count: 0
    get admins_user_membership_path(@buyer, **args.merge(review_decision: "reject"))
    assert_select "#fee-decision strong", text: "39 元"
    assert_select "#fee-decision textarea[required]"
    assert_select "#fee-decision [data-panel]", count: 0
    before = @row.reload.attributes
    [ "", "39.01" ].each do |value|
      input = { amount: value, decision: "approve", number: @number, intent: "end" }
      post fee_review_admins_user_membership_path(@buyer, fee_id: @row.id), params: { service_review: input, recalculate: "1" }
      assert_response :unprocessable_content
      assert_select "#service-review [data-review-step='1'] [data-review-error][data-amount-error][hidden]"
      assert_select "#service_review_amount[value='#{value}']"
      assert_select "#service-review [data-admin-submit][disabled]"
    end
    assert_equal before, @row.reload.attributes
  end

  test "covered exit never creates a payment or refund" do
    original = buy("gold", 9900)
    publish(price: 8900)
    buy("diamond", 0)
    apply
    sign_in @desk
    get admins_tasks_path(desk: "aftercare", issue: "fee", q: @number)
    assert_select "tbody tr", count: 1, text: /#{@number}/
    get admins_user_membership_path(@buyer, fee_id: @row.id, review_number: @number, review_decision: "approve")
    assert_select "#service-review [data-panel]", count: 3
    assert_select "#service-review [data-panel='1']", text: /零差额升级/
    assert_select "#service-review [data-panel='3']", text: /通过后立即撤销升级/
    assert_select "#service-review #service_review_amount, #service-review [data-suggestion]", count: 0
    assert_select "#service-review", text: /拟退金额|原实付|可退上限|退款成功后/, count: 0
    approve
    assert_equal "ended", @row.reload.state
    assert_nil @row.payment_no
    assert_empty @row.refunds
    assert_equal "none", @row.refund_status
    assert_equal original.number, account.current["purchase"]
  end

  test "same account in a different app, signed edits, finance separation and no raw reason" do
    buy
    assert_raises(Patients::Denied) { Purchase.quote(@buyer, "gold") }
    assert_raises(Patients::Denied) { Request.preview(@c, @row.id, intent: "end") }
    ticket = Request.preview(@b, @row.id, intent: "end", requested_cents: 3000).fetch("ticket")
    @number = Request.request!(@b, @row.id, ticket: ticket, reason: "隐私说明")["refund_no"]
    assert_not_includes @row.reload.refund.to_json, "隐私说明"
    sign_in @desk
    args = { fee_id: @row.id, back: { from: "roster", q: "山茶" } }
    get admins_user_membership_path(@buyer, **args, review_number: @number, review_decision: "approve")
    assert_response :success
    assert_select "#service-review [data-panel]", count: 3
    assert_includes response.body, "隐私说明"
    assert_select "#service-review [data-panel='1']" do
      assert_select ".bg-gray-50 .text-primary", text: "39 元"
      assert_select "#service_review_amount[data-requested-cents='3000'][data-ceiling-cents='3900']"
      assert_select ".form-hint button[data-suggestion='30']"
      assert_select "#service_review_intent[data-enhanced-select=single] option[selected][value=end]"
      assert_select "[name='service_review[party]']", count: 0
    end
    assert_select "#service-review [data-panel='2'] .list-group-item", count: 3
    assert_select "#service-review [data-panel='3'] aside", text: /原单与申请/
    assert_select "#service-review [data-panel='3'] [role=table]", text: /升级可抵/
    assert_select "#service-review [data-panel='3']" do
      assert_select "button[type=button][data-to].link-primary svg", count: 2
      assert_select "button[type=button][data-details][aria-controls=review-details] span", text: "展开明细"
      assert_select ".btn-link", count: 0
    end
    assert_select "#service-review [data-over-request]", count: 0
    token = css_select('#service-review input[name="service_review[ticket]"]').first["value"]
    path = fee_review_admins_user_membership_path(@buyer, **args)
    input = { number: @number, decision: "approve", amount: "30.25", intent: "retain", ticket: token }
    post path, params: { service_review: input }
    assert_response :unprocessable_content
    post path, params: { service_review: input, recalculate: "1" }
    assert_response :success
    assert_select "#service-review [data-over-request]", text: /多退 0.25 元/
    assert_select "#service_review_review_note[required]"
    assert_select "#service-review [data-panel='3'] [role=table]", text: /8.75 元/
    input[:ticket] = css_select('#service-review input[name="service_review[ticket]"]').first["value"]
    post path, params: { service_review: input }
    assert_response :unprocessable_content
    input[:review_note] = "另行核定差额"
    post fee_review_admins_user_membership_path(@other, **args), params: { service_review: input }
    assert_response :forbidden
    post path, params: { service_review: input }
    assert_response :see_other
    assert_includes response.location, "roster"
    assert_equal 3025, channel_item["amount_cents"]
    assert_equal 0, @row.refunded
    post path, params: { service_review: input }
    assert_response :unprocessable_content
    get admins_refund_records_path
    assert_response :forbidden
    sign_out @desk
    sign_in @admin
    get admins_refund_records_path(q: @row.number)
    assert_response :success
    assert_includes response.body, "会费退款"
    assert_includes response.body, @number
    assert_not_includes response.body, "隐私说明"
    assert_not_includes response.body, "另行核定差额"
    get admins_payment_records_path(q: @row.payment_no)
    assert_response :success
    assert_includes response.body, "查看会员购买单"
    get admins_operation_log_path(Log.find_by!(action: "membership.fee", actor_id: @desk.id, actor_type: "Admin"))
    assert_response :success
    assert_includes response.body, @number
    assert_not_includes response.body, "另行核定差额"
  end

  test "unsettled result keeps credit reserved and prevents the next decision until closed" do
    buy
    apply("retain", 900)
    first = @number
    approve
    send_once
    apply("end", 1000)
    second = @number
    assert_equal 3000, @preview.dig("cash", "ceiling_cents")
    assert_raises(Catalog::Error) { approve }
    assert_raises(Memberships::Conflict) { Purchase.quote(@a, "gold") }
    @number = first
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal "failed", channel_item["status"]
    assert_equal "silver", account.current["level"]
    @number = second
    approve({}, decision: "reject")
    assert_equal 3900, @row.reload.available
    @number = first
    approve({}, decision: "reapply")
    assert_equal first, @row.reload.refund_items.last["previous_refund_no"]
    assert_not_equal first, @row.refund_items.last["refund_no"]
    assert_raises(Catalog::Error) { approve({}, decision: "reapply") }
  end

  test "a later independent automatic qualification has no old credit and survives a late refund" do
    buy
    apply
    approve
    send_once
    2.times do
      Memberships::Account.write(@buyer) { |a| a.complete!(number: BusinessNumber.generate, kind: "service", cents: 10000) }
    end
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal "ended", @row.reload.state
    assert_equal "auto", account.current["source"]
    assert_equal "gold", account.current["level"]
    assert_equal 19900, Purchase.quote(@a, "diamond")["due"]
  end

  test "a full price successor protects the effective predecessor even without credit" do
    prior = buy
    publish(mode: "full")
    buy("gold", 9900)
    assert_equal 0, @row.data["credit"]
    assert_raises(Catalog::Error) { Request.preview(@b, prior.id, intent: "end") }
    apply
    approve
    success
    assert_equal prior.number, account.current["purchase"]
    publish
    assert_equal 6000, Purchase.quote(@a, "gold")["due"]
  end

  test "stale price at confirmation, checkout and settlement plus verified duplicate notification" do
    old = Purchase.quote(@a, "diamond")
    publish(price: 20000)
    assert_raises(Memberships::Conflict) { Purchase.confirm!(@a, ticket: old["ticket"]) }
    order = Purchase.confirm!(@a, ticket: Purchase.quote(@a, "diamond")["ticket"])
    publish
    assert_raises(Memberships::Conflict) { @checkout.checkout!(order.id) }
    @checkout.check!(order.id, close: true)
    assert_equal "closed", order.reload.state
    buy("diamond", 19900, pay: false)
    publish(price: 20000)
    2.times { notify(@row, data(@row)) }
    assert_response :success
    assert_equal "reconcile", @row.reload.state
    assert_equal "basic", account.current["level"]
    apply("balance")
    approve
    success
    assert_equal 19900, @row.refunded
    assert_equal "basic", account.current["level"]
  end

  test "a matching automatic upgrade at payment cannot be sold twice" do
    buy(pay: false)
    Memberships::Account.write(@buyer) { |a| a.complete!(number: BusinessNumber.generate, kind: "service", cents: 5000) }
    notify(@row, data(@row))
    assert_response :success
    assert_equal "reconcile", @row.reload.state
    assert_equal "auto", account.current["source"]
    assert_equal 9900, Purchase.quote(@a, "gold")["due"]
  end

  test "audit rollback after channel success recovers by original number without sending again" do
    buy
    apply
    approve
    send_once
    lookup { receipt("ABNORMAL") }
    @runner.run!
    assert_equal "abnormal", channel_item["issue"]
    fail_audit = ->(log) { raise "audit" if log.details["operation"] == "refund_succeeded" }
    begin
      Log.set_callback(:create, :before, fail_audit)
      lookup { receipt("SUCCESS", cash: @amount) }
      assert_raises(RuntimeError) { @runner.run! }
      assert_equal "processing", channel_item["status"]
      assert_equal "silver", account.current["level"]
      assert_equal 0, @row.refunded
    ensure
      Log.skip_callback(:create, :before, fail_audit)
    end
    lookup { receipt("SUCCESS", cash: @amount) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
    assert_equal "basic", account.current["level"]
    @runner.run!
    assert_equal 1, @sent
  end

  test "recheck permission and stale approval before handoff; never accept legacy facts as verified" do
    buy
    apply
    previous = Review.preview(@desk, @row.id, number: @number)
    publish
    assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, number: @number, ticket: previous.ticket) }
    assert_raises(Memberships::Denied) do
      PeizhenMemberships.request_refund!(buyer: @buyer, original: @row.number, number: "legacy", cents: 1, intent: "end")
    end
    approve
    @desk.update!(enabled: false)
    assert_raises(Catalog::Error) { @runner.run! }
    assert_equal "blocked", channel_item["issue"]
    assert_nil channel_item["attempted"]
    assert_equal 0, @sent
    @row.update!(payment: @row.payment.except("transaction_no"))
    assert_raises(Catalog::Error) { MembershipFees::Plan.verify_source!(@row) }
    legacy = account.records.create!(kind: "purchase", number: "prior", cents: 5000, state: "active")
    assert_raises(Patients::Denied) { Request.preview(@a, legacy.id, intent: "end") }
  end

  test "an explicit manual same-level decision requires an explanation and carries no credit" do
    buy
    apply
    changes = { "intent" => "manual" }
    quote = Review.preview(@desk, @row.id, number: @number, changes: changes)
    assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, number: @number, ticket: quote.ticket, changes: changes) }
    approve(changes)
    success
    assert_equal "manual", account.current["source"]
    assert_equal "silver", account.current["level"]
    assert_equal 9900, Purchase.quote(@a, "gold")["due"]
  end

  test "only the realized discount on this acquisition is evidence, never a fee deduction" do
    levels = Memberships::Rules.current.levels
    levels.first.merge!("minimum" => 20000, "discount" => 1000)
    Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version,
      basis: "count", mode: "difference", levels: levels, reason: "明确权益")
    fee = buy
    @values[:service_version] = @service.lock_version
    @row = submit(choice: "member")
    assert_equal 1000, @row.checkout["discount"]
    @transaction = @transaction.next
    start(@row, setup: false)
    notify(@row, data(@row))
    assert_response :success
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    begin_service
    travel 4.hours
    flow = Appointments::Completion
    as_worker { flow.submit!(@session, @row.id, **current(@row.reload)) }
    flow.confirm!(@b, @row.id, version: version)
    number = @row.order_no
    @row = fee
    apply
    quote = Review.preview(@desk, fee.id, number: @number)
    assert_equal [ number ], quote.basis.dig("evidence", "confirmed")
    assert_equal 1000, quote.basis.dig("evidence", "discount")
    assert_equal 3900, quote.actions["amount_cents"]
    assert_equal "auto", quote.basis.dig("after", "source")
  end

  test "buyer withdrawal during payment keeps verified money under reconciliation, not a new level" do
    buy(pay: false)
    @identity.update!(status: "disabled")
    notify(@row, data(@row))
    assert_response :success
    assert_equal 3900, @row.reload.paid
    assert_equal "reconcile", @row.state
    assert_receipt_progress "qualification"
    assert_equal "basic", account.current["level"]
    assert_raises(Catalog::Error) { Request.preview(@b, @row.id, intent: "balance") }
  end

  test "after success a missing previous receipt only defers the level, retry is isolated" do
    silver = buy
    buy("gold", 6000)
    apply
    approve
    send_once
    original = silver.payment.deep_dup
    silver.update!(payment: original.except("verified"))
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal "succeeded", channel_item["status"]
    assert_equal 6000, @row.refunded
    assert channel_item["follow_up"].present?
    assert_receipt_progress "level"
    check_receipt_link("remedies", "fee", @number, "fee-refund-#{@number}")
    assert_raises(Memberships::Conflict) { Purchase.quote(@a, "diamond") }
    silver.update!(payment: original)
    approve({}, decision: "retry")
    assert_empty channel_item["follow_up"]
    assert_equal silver.number, account.current["purchase"]
    assert_receipt_progress
    assert_raises(Catalog::Error) { approve({}, decision: "retry") }
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal 1, @sent
    assert_equal 1, account.events.where(action: "refund").count
  end

  test "cash and currency mismatch cannot finalize or consume a different receipt" do
    buy
    apply
    approve
    send_once
    bad = receipt("SUCCESS", cash: @amount)
    bad["amount"]["currency"] = "USD"
    notice(bad)
    assert_not response.successful?
    assert_equal 0, @row.reload.refunded
    assert_equal "mismatch", channel_item["issue"]
    assert_equal "silver", account.current["level"]
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal 3900, @row.reload.refunded
    assert_equal 1, @sent
  end

  test "cashier timeout uses the original query and confirmed close, then holds a late receipt for review" do
    buy(pay: false)
    assert_receipt_progress
    travel 16.minutes
    assert_receipt_progress "query"
    state = "NOTPAY"
    stub_query(@row) { data(@row, state: state) }
    stub_close(@row) { state = "CLOSED" }
    @checkout.check!(@row.id)
    assert_equal "closed", @row.reload.state
    notify(@row, data(@row))
    assert_response :success
    assert_equal "late", @row.reload.payment["issue"]
    assert_receipt_progress "check"
    check_receipt_link("collections", "fee", @row.payment_no, "fee-#{@row.id}")
    assert_equal @transaction, @row.payment["transaction_no"]
    assert_nil @row.paid
    assert_equal "basic", account.current["level"]
  end

  test "duplicate success and financial projections cannot create a second purchase or payment" do
    buy
    notify(@row, data(@row))
    assert_response :success
    assert_equal 1, account.events.where(action: "settle").count
    assert_match(/\A\d{12}\z/, @row.number)
    assert_match(Payments::NUMBER, @row.payment_no)
    assert_empty Order.where(user: @buyer)
    assert_empty PassPurchase.where(user: @buyer)
    assert_empty PointOperation.where(user: @buyer)
    assert_raises(Memberships::Denied) do
      Memberships::Account.write(@buyer) { |a| a.prepare!(number: @row.number) }
    end
  end

  test "original payment identity cannot be replaced by a trusted flag or another receipt" do
    buy(pay: false)
    assert_raises(Memberships::Denied) do
      MembershipFees::Account.write(@buyer) { |a| a.settle!(number: @row.number, cents: @row.cents, outcome: "paid") }
    end
    assert_equal "paying", @row.reload.state
    notify(@row, data(@row))
    assert_response :success
    assert_equal 3900, @row.reload.paid
    first = @row
    buy("gold", 6000, pay: false)
    @transaction = first.payment["transaction_no"]
    notify(@row, data(@row))
    assert_response :bad_request
    assert_equal "silver", account.current["level"]
    assert_nil @row.reload.paid
  end

  test "the same payment allocator skips new fee numbers for appointments and vice versa" do
    original = Payments.method(:generate_number)
    buy
    @values[:service_version] = @service.lock_version
    row = submit(at: nil, person: nil)
    candidates = [ @row.payment_no, original.call ]
    Payments.define_singleton_method(:generate_number) { candidates.shift || raise("too many attempts") }
    start(row, setup: false)
    assert_empty candidates
    assert_not_equal @row.payment_no, row.payment_no
    candidates.push(row.payment_no, original.call)
    buy("gold", 6000)
    assert_empty candidates
    assert_not_equal @row.payment_no, row.payment_no
  ensure
    Payments.define_singleton_method(:generate_number, original)
  end

  test "a difference request with no amount reserves the cap without approving a full refund that preserves credit" do
    buy
    apply("retain")
    assert_nil channel_item["requested_cents"]
    assert_equal 3900, channel_item["amount_cents"]
    assert_raises(Catalog::Error) { approve }
    approve({ "amount" => "38.99" })
    assert_equal 1, @row.available
    success
    assert_equal 1, @row.net
    assert_equal 9899, Purchase.quote(@a, "gold")["due"]
  end

  test "a rejected adjustment does not release other reservations and review audit failure rolls back" do
    buy
    apply("end", 1200)
    first = @number
    apply("end", 3100)
    assert_equal 2700, @preview.dig("cash", "ceiling_cents")
    assert_equal 2700, channel_item["amount_cents"]
    quote = Review.preview(@desk, @row.id, number: @number)
    assert_equal 2700, quote.basis.dig("cash", "ceiling_cents")
    assert_raises(Catalog::Error) { approve({ "amount" => "27.01" }) }
    callback = ->(log) { raise "audit failed" if log.action == "membership.fee" }
    begin
      Log.set_callback(:create, :before, callback)
      assert_raises(RuntimeError) { approve({}, decision: "reject") }
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_equal 0, @row.reload.available
    assert_equal "requested", channel_item["status"]
    approve({}, decision: "reject")
    assert_equal 2700, @row.reload.available
    assert_equal [ first ], @row.pending_refunds.pluck("refund_no")
  end
end
