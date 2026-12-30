require "test_helper"
require_relative "../support/receipt_task_checks"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service appointment_refund_channel].each { |name| require_relative "../support/#{name}" }

class PassSaleRefundTest < ActionDispatch::IntegrationTest
  include ReceiptTaskChecks
  include AppointmentService
  include AppointmentRefundChannel
  Request = PassSales::Request
  Review = PassSales::Review

  test "configured refund sends one approved pass sale refund then only queries the original" do
    purchase
    request_card("revoke_groups", 9000, { "pickup" => 2 })
    approve
    verify_configured_refund
  end

  setup do
    @sent = 0
    @reference = "500000000000000000011"
    @operator = create_authorized_admin!(username: "pass_ops", role: "operator")
    @admin = create_authorized_admin!(username: "pass_admin", role: "super_admin")
  end

  def purchase(number: BusinessNumber.generate, price: 90000, combo: true, stock: nil, version: "v3", legacy: false, points: false, discount: nil, missing: false, pay: true)
    @version = version
    group = { "title" => "陪诊", "items" => [ @service.code ], "units" => combo ? 3 : 6,
      "names" => { @service.code => @service.name }, "durations" => { @service.code => @service.duration } }
    groups = { "office" => group }
    if combo
      group["reference_cents"] = 30000 unless missing
      groups["pickup"] = group.merge("title" => "代取", "reference_cents" => 5000, "units" => 2)
    end
    @plan = MarketingOffer.create!(name: "安心门诊卡", kind: "plan", enabled: true, stock: stock, terms: { groups: groups, price: price,
      unequal: combo, activation: "first", gift: true, days: 90, activate_days: 30, redeem: true, reward_enabled: true })
    if discount
      @coupon = Coupon.create!(user: @buyer, app: @mini_program, state: "available", source: "claim",
        marketing_offer: MarketingOffer.create!(name: "购卡礼遇", kind: "coupon", enabled: true, terms: {}),
        starts_at: 1.day.ago, expires_at: 2.days.from_now,
        snapshot: { name: "购卡礼遇", scope: "plans", plans: [ @plan.id ], minimum: 0, discount: discount, points: true })
    end
    options = { offer: @plan, user: @buyer, use_points: points, coupon: @coupon }
    @row = Marketing::Passes.reserve!(**options, app: @mini_program, number: number,
      version: @plan.lock_version, expected: Marketing::Passes.price(**options), deadline: 30.minutes.from_now)
    travel 2.seconds
    if legacy || @row.payable.zero?
      Marketing::Passes.settle!(purchase: @row, outcome: "paid", cents: @row.payable, paid_at: Time.current)
    else
      generate_payment_keys
      configure(version)
      stub_wechat(version, :post, version == "v2" ? "/pay/unifiedorder" : "/v3/pay/transactions/jsapi") do
        { "trade_type" => "JSAPI", "prepay_id" => "wx_test_prepay" }
      end
      PassSales::Checkout.new(@a, http: HttpConnection).checkout!(@row.id, client_ip: "127.0.0.1")
      return @row.reload unless pay
      notify(@row.reload, data(@row))
      assert_response :success
    end
    @card = @row.reload.pass_card
    assert @card
  end

  def with_payment_numbers(*numbers)
    original = Payments.method(:generate_number)
    Payments.define_singleton_method(:generate_number) { numbers.shift || raise("too many attempts") }
    yield
    assert_empty numbers
  ensure
    Payments.define_singleton_method(:generate_number, original)
  end

  test "the desk requires both the buyer and the current holder for a transferred pass" do
    purchase
    token = Marketing::Passes.gift!(card: @card, user: @buyer, number: "friend", deadline: 1.hour.from_now)
    Marketing::Passes.receive!(token: token, user: @other)
    request_card
    sign_in @desk
    filters = { desk: "aftercare", issue: "purchase", q: @number, app_id: @row.app_id }
    get admins_tasks_path(filters)
    assert_select "tbody tr", count: 1
    link = css_select("tbody a").first["href"]
    assert_equal "pass-refund-#{@number}", URI(link).fragment
    get link
    assert_response :ok
    assert_select "#pass-refund-#{@number}"
    assert_select "#pass-usage", text: /整卡冻结.*账面剩余/m
    assert_equal %w[3 0 3 0 2 0 2 0], css_select("#pass-usage dd").map(&:text)
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    [ @buyer, @other ].each do |visible|
      grant.update!(settings: grant.settings.merge("user_ids" => [ visible.id ]))
      get admins_tasks_path(filters)
      assert_select "tbody tr", count: 0
      get link
      assert_response :not_found
    end
    assert_equal "requested", channel_item["status"]
  end

  test "purchase and payment use their own Beijing dates and preserve the six digit random suffix" do
    original = SecureRandom.method(:random_number)
    SecureRandom.define_singleton_method(:random_number) { |limit| limit == 1_000_000 ? 42 : original.call(limit) }
    date = Time.current.in_time_zone("Asia/Shanghai").to_date
    travel_to Time.utc(date.year, date.month, date.day, 15, 59, 59)
    purchase
    assert_equal date.strftime("%y%m%d") + "000042", @row.number
    assert_equal date.next_day.strftime("%Y%m%d") + "000001000042", @row.payment_no
    travel 1.second
    request_card
    assert_equal date.next_day.strftime("%Y%m%d") + "000002000042", @number
    assert_equal @transaction, @row.payment["transaction_no"]
  ensure
    SecureRandom.define_singleton_method(:random_number, original)
  end

  test "appointment and pass checkouts skip each other's payment numbers and keep their receipts separate" do
    serving(cash: true)
    order = @row
    other = reserve
    @transaction = @transaction.succ
    candidate = Time.current.in_time_zone("Asia/Shanghai").strftime("%Y%m%d%H%M%S") + "000042"
    with_payment_numbers(order.payment_no, candidate) { purchase }
    assert_equal candidate, @row.payment_no
    with_payment_numbers(*([ candidate ] * 5)) do
      assert_raises(Payments::Unavailable) { @pay.checkout!(other.id) }
    end
    assert_nil other.reload.payment_no
    with_payment_numbers(candidate, order.payment_no, candidate.succ) { start(other, setup: false) }
    assert_equal candidate.succ, other.payment_no
    notify(other, data(other))
    assert_not response.successful?
    assert_nil other.reload.paid_at
    assert_equal @transaction, @row.reload.payment["transaction_no"]
    assert_equal 29800, order.reload.paid
  end

  test "ambiguous legacy payment numbers do not deliver or mark an unrelated order" do
    purchase
    @values[:service_version] = @service.lock_version
    order = submit
    context = @row.payment.slice("channel", "mch_id", "version", "config_ref", "appid", "payer_id", "prepay_attempted")
    order.update!(payment_no: @row.payment_no, payment: context)
    notify(@row, data(@row))
    assert_not response.successful?
    assert_equal context, order.reload.payment
    assert_nil order.paid_at
    assert_nil @row.reload.payment["issue"]
    assert_equal 1, PassCard.where(pass_purchase: @row).count
  end

  test "an older pass keeps its original external numbers through payment replay and finance lookup" do
    old = "91261219100001000042"
    with_payment_numbers(old) { purchase(number: "KC2026121930002") }
    notify(@row, data(@row))
    assert_response :success
    request_card
    approve
    refund_success
    assert_equal [ "KC2026121930002", old ], @row.values_at(:number, :payment_no)
    sign_in @operator
    [ @row.number, old, @transaction ].each do |term|
      get admins_payment_records_path(q: term)
      assert_response :success
      assert_select ".modal-body", text: /#{@row.number}.*#{old}.*#{@transaction}/m
    end
    [ @row.number, old, @number, @reference ].each do |term|
      get admins_refund_records_path(q: term)
      assert_response :success
      assert_includes response.body, @number
      assert_includes response.body, @reference
    end
  end

  def request_card(action = "void", amount = nil, counts = {})
    @preview = Request.preview(@a, @row.id, action: action, requested_cents: amount, counts: counts)
    @params = { ticket: @preview["ticket"], reason: "后续安排有变" }
    @number = Request.request!(@b, @row.id, **@params).fetch("refund_no")
  end

  def approve(changes = {})
    options = { number: @number, changes: { "party" => "user" }.merge(changes) }
    @quote = Review.preview(@desk, @row.id, **options)
    Review.decide!(@desk, @row.id, ticket: @quote.ticket, note: "已核实履约与购卡约定", **options)
    runner
  end

  def runner
    @amount = channel_item["amount_cents"]
    @runner = PassSales::Execution.new(@row.id, refund_no: @number, http: HttpConnection)
  end

  def channel_item = @row.reload.refund_items.find { |r| r["refund_no"] == @number }

  def refund_success
    send_once
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal "succeeded", channel_item["status"]
    assert_empty channel_item["follow_up"]
  end

  test "pass usage groups include earlier redemptions and both holds regardless of the detail page" do
    purchase
    request_card("revoke_groups", 4500, { "pickup" => 1 })
    booked(card: @card)
    %w[confirmed returned].concat([ "closed" ] * 20).each do |state|
      @card.pass_entries.create!(number: BusinessNumber.generate, user: @buyer, kind: "use",
        state: state, bucket: "office", item: @service.code, units: 1)
    end
    @card.pass_entries.create!(number: BusinessNumber.generate, user: @buyer, kind: "refund",
      state: "failed", bucket: "pickup", units: 1)
    sign_in @desk
    [ 1, 2 ].each do |page|
      get admins_benefit_path("plan", @row, owner: @buyer, entry_page: page)
      assert_response :success
      assert_select "#pass-payment", text: /剩余可用|兑换组/, count: 0
      assert_select "#pass-payment", text: /方案允许转赠.*是/m
      assert_select "#pass-payment + #pass-usage + #pass-refunds + #uses"
      assert_select "#pass-usage h3", count: 2
      assert_select "#pass-usage", text: /#{@service.duration} 分钟.*单次退款参考 300 元/m
      assert_select "#pass-usage", text: /售后作废|账面剩余/, count: 0
      assert_equal %w[3 1 1 1 2 1 1 0], css_select("#pass-usage dd").map(&:text)
    end
  end

  test "long refund reasons open in place and the request time comes last" do
    purchase
    reason = "家人复诊时间调整，希望保留代取报告次数并退回门诊陪同部分。" * 6
    preview = Request.preview(@a, @row.id, action: "void", requested_cents: nil, counts: {})
    @number = Request.request!(@b, @row.id, ticket: preview["ticket"], reason: reason).fetch("refund_no")
    sign_in @desk
    get admins_benefit_path("plan", @row)
    assert_select "script[src*=long_text]", count: 1
    assert_select "#pass-refund-#{@number}" do
      assert_select ".badge.bg-warning-lt", text: "待审核"
      assert_select "[data-long-text] #long-#{@number}-reason", text: reason
      assert_select "dl > div:last-child dt", text: "申请时间"
    end
  end
  test "pass usage labels unavailable balances through gift and expiry" do
    purchase
    sign_in @desk
    path = admins_benefit_path("plan", @row)
    Marketing::Passes.gift!(card: @card, user: @buyer, number: "gift", deadline: 1.hour.from_now)
    get path
    assert_select "#pass-usage", text: /转赠中.*账面剩余/m
    travel 2.hours
    get path
    assert_select "#pass-usage", text: /可用/
    travel_to @card.activate_by
    get path
    assert_select "#pass-usage", text: /已过期.*账面剩余/m
    assert_equal %w[3 3 0 0 2 2 0 0], css_select("#pass-usage dd").map(&:text)
  end

  test "group review and replay lock both the payer and the applicant before the buyer" do
    purchase
    request_card("revoke_groups", 9000, { "pickup" => 2 })
    assert_bindings_first("UPDATE") do
      assert_equal @number, Request.request!(@b, @row.id, **@params).fetch("refund_no")
    end
    assert_bindings_first("SHARE") { approve }
    assert_equal [ "approved" ], @row.reload.refund_items.pluck("status")
    assert_equal 2, @card.pass_entries.where(kind: "refund", state: "held").sum(:units)
    assert_bindings_first("SHARE", manual: true) do
      @runner.with_payment(@row.payment_no) { |payment| assert_not payment.refund(@number)["attempted"] }
    end
    send_once
    @desk.update!(enabled: false)
    UserApp.for_app(@apps.last).find_by!(user: @buyer).update!(status: "disabled")
    lookup { receipt("SUCCESS", cash: @amount, query: true) }
    @runner.run!
    assert_equal [ 1, 9000 ], [ @sent, @row.reload.refunded ]
  end

  test "a return via another app locks the booking and applicant bindings before the account" do
    purchase
    @row = booked(card: @card)
    begin_service
    travel 4.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Appointments::Completion.confirm!(@a, @row.id, version: version)
    proof = Appointments::PassReturn.preview(@a, @row.id)
    input = { ticket: proof.fetch("ticket"), reason: "已核对实际服务" }
    claim = Appointments::PassReturn.request!(@b, @row.id, **input)
    assert_bindings_first("UPDATE") { assert_equal claim, Appointments::PassReturn.request!(@b, @row.id, **input) }
    review = Appointments::PassReturnReview
    number = claim.fetch("number")
    quote = review.preview(@desk, @row.id, number: number)
    assert_bindings_first("SHARE") { review.decide!(@desk, @row.id, number: number, ticket: quote.ticket) }
    assert_equal [ "returned" ], @card.pass_entries.where(kind: "use").pluck(:state)
    assert_equal 1, MarketingEvent.where(action: "return_use", pass_card: @card).count
  end

  # Observe the actual lock order without relying on a sleep or a deadlock timeout.
  def assert_bindings_first(mode, manual: false)
    locks = []
    owner = Thread.current
    capture = lambda do |*args|
      event = args.last
      sql = event[:sql]
      next unless owner == Thread.current && sql.match?(/FROM "(admins|settings|user_apps|users)" .*FOR (UPDATE|SHARE)/)
      locks << [ sql, event[:row_count] ]
    end
    ActiveSupport::Notifications.subscribed(capture, "sql.active_record") { yield }
    if manual
      assert_match(/FROM "admins" .*FOR UPDATE/, locks.shift.first)
      assert_match(/FROM "settings" .*FOR UPDATE/, locks.shift.first)
    end
    locks.select! { |sql, _| sql.match?(/FROM "(user_apps|users)"/) }
    assert_match(/FROM "user_apps" .*ORDER BY "user_apps"."id" ASC FOR #{mode}/, locks.first.first)
    assert_equal 2, locks.first.last
    assert locks.any? { |sql, _| sql.match?(/FROM "users" .*FOR UPDATE/) }
  end

  test "only selected shares are held and retired while appointments can use the rest" do
    purchase
    request_card("revoke_groups", 9000, { "pickup" => 2 })
    assert_equal 9000, @preview.dig("cash", "reference_cents")
    assert_equal({ "office" => 3, "pickup" => 0 }, @card.reload.remaining)
    assert_not @card.refund_frozen?
    assert_equal @number, Request.request!(@a, @row.id, **@params)["refund_no"]
    approve
    refund_success
    assert_equal 9000, @row.refunded
    assert_equal "paid", @row.state
    assert_equal 81000, Memberships::Account.read(@buyer).progress["amount"]
    assert_equal 1, @sent
    sign_in @desk
    get admins_benefit_path("plan", @row)
    assert_select "#pass-usage", text: /售后作废/
    assert_equal %w[3 3 0 0 0 2 0 0 0 2], css_select("#pass-usage dd").map(&:text)
  end

  test "whole card exit followed by cash only does not restore stock or retire twice" do
    purchase(price: 200000, combo: false)
    request_card("void", 195000)
    approve
    refund_success
    assert_equal "retired", @row.state
    assert_equal 5000, Memberships::Account.read(@buyer).progress["amount"]
    @reference = @reference.succ
    request_card("keep", 5000)
    approve("amount" => "50")
    refund_success
    assert_equal "refunded", @row.state
    assert_equal 0, Memberships::Account.read(@buyer).progress["amount"]
    assert_equal 1, @card.pass_entries.count
    sign_in @desk
    get admins_benefit_path("plan", @row)
    assert_select "#pass-usage", text: /已作废.*账面剩余/m
    assert_equal %w[6 0 0 0 6], css_select("#pass-usage dd").map(&:text)
  end

  test "shared marketing detail and finance projections keep the approval signed and scoped" do
    purchase
    request_card("revoke_groups", 7500, { "pickup" => 2 })
    sign_in @desk
    path = admins_benefit_path("plan", @row, owner: @buyer, review_number: @number, review_decision: "approve")
    get path
    assert_response :success
    assert_select "#service-review form[data-review-step]"
    assert_select "#service-review [data-panel='1'] .bg-gray-50 .text-primary", count: 1
    assert_select "#service-review [data-panel='1'] #service_review_party[data-enhanced-select=single]"
    assert_select "#service-review [data-panel='3'] aside", text: /原单与申请/
    assert_select "[data-panel='2']", text: /会员/
    assert_not_includes response.body, "核定保留"
    get admins_refund_records_path
    assert_response :forbidden
    options = { service_review: { number: @number, amount: "90", party: "user", decision: "approve" } }
    url = pass_review_admins_benefit_path("plan", @row, owner: @buyer, page: 2)
    post url, params: options.merge(recalculate: "1")
    assert_response :success
    ticket = css_select("#service-review input[name='service_review[ticket]']").first["value"]
    options[:service_review].merge!(ticket: ticket, review_note: "与双方确认按原约定处理")
    post url, params: options
    assert_response :see_other
    assert_includes response.location, "owner=#{@buyer.id}"
    post url, params: options
    assert_response :unprocessable_content
    sign_in @operator
    get admins_refund_records_path(q: @row.number)
    assert_response :success
    assert_includes response.body, "购卡退款"
    assert_includes response.body, @number
    assert_not_includes response.body, "后续安排有变"
    get admins_payment_records_path(q: @row.payment_no)
    assert_response :success
    assert_includes response.body, "查看购卡单"
    assert_not_includes response.body, @identity.openid
  end

  test "cumulative theoretical rounding ignores a negotiated adjustment and restores the tail" do
    purchase(combo: false, price: 100000, version: "v2")
    request_card("revoke_groups", 70000, { "office" => 4 })
    assert_equal 66667, @preview.dig("cash", "reference_cents")
    approve("amount" => "650")
    refund_success
    @reference = @reference.succ
    request_card("revoke_groups", 34000, { "office" => 2 })
    assert_equal [ 33333, 35000 ], @preview["cash"].values_at("reference_cents", "ceiling_cents")
    approve("amount" => "350")
    assert_equal "void", channel_item["card_action"]
    refund_success
    assert_equal 100000, @row.refunded
    assert_equal "refunded", @row.state
  end

  test "only the original buyer can request after receipt and gift transfer" do
    purchase
    assert_raises(Patients::Denied) { Request.preview(@c, @row.id, action: "void") }
    assert_raises(Patients::Denied) { Request.preview(@buyer, @row.id, action: "void") }
    token = Marketing::Passes.gift!(card: @card, user: @buyer, number: "friend", deadline: 1.hour.from_now)
    assert_raises(Catalog::Error) { request_card }
    Marketing::Passes.receive!(token: token, user: @other)
    assert_raises(Patients::Denied) { Request.preview(@c, @row.id, action: "void") }
    request_card
    assert_equal "manual", channel_item["decision"]
    approve
    refund_success
    assert_equal 0, @buyer.reload.points
    assert_equal 0, @other.reload.points
    assert_equal 0, Memberships::Account.read(@buyer).progress["amount"]
    assert_not MembershipRecord.exists?(user: @other)
  end

  test "an old payment flag is not channel evidence" do
    purchase(legacy: true)
    assert_raises(Catalog::Error) { request_card }
    assert_empty @row.reload.refund_items
    assert_empty @card.pass_entries
  end

  test "unknown outcomes retain the original shares, audit rollback never leads to a second send" do
    grant_points(500)
    purchase(points: true)
    request_card
    approve
    send_once
    lookup { receipt("ABNORMAL") }
    @runner.run!
    assert_equal "abnormal", channel_item["issue"]
    assert_equal "held", @card.reload.status
    assert_raises(Marketing::Error) { Marketing::Passes.resolve_refund!(entry: @card.pass_entries.first, outcome: "success", cents: 0) }
    callback = ->(log) { raise "audit" if log.details["operation"] == "refund_succeeded" }
    begin
      Log.set_callback(:create, :before, callback)
      lookup { receipt("SUCCESS", cash: @amount) }
      assert_raises(RuntimeError) { @runner.run! }
      assert_equal "processing", channel_item["status"]
      assert_equal "held", @card.reload.status
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    notice(receipt("SUCCESS", cash: @amount))
    assert_response :success
    assert_equal "succeeded", channel_item["status"]
    assert_empty channel_item["follow_up"]
    notice(receipt("SUCCESS", cash: @amount))
    @runner.run!
    assert_equal 1, @sent
    assert_equal 500, @buyer.reload.points
    assert_equal 1, PointOperation.where(user: @buyer, kind: "return").count
  end

  test "stale and denied decisions, manual adjustment, rejection and other shares" do
    purchase
    request_card("revoke_groups", 8000, { "pickup" => 2 })
    first = @number
    quote = Review.preview(@desk, @row.id, number: first, decision: "reject")
    Marketing::Passes.extend!(card: @card, user: @buyer, actor: @desk, number: "extend", reason: "协商延期", until_time: 60.days.from_now)
    request_card("keep", 5000)
    assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, number: first, decision: "reject", ticket: quote.ticket, note: "不符合条件") }
    assert_equal 82000, @preview.dig("cash", "ceiling_cents")
    assert_raises(Catalog::Error) { approve("amount" => "820.01") }
    assert_raises(Marketing::Error) { Marketing::Passes.gift!(card: @card, user: @buyer, number: "busy", deadline: 1.hour.from_now) }
    quote = Review.preview(@desk, @row.id, number: first, decision: "reject")
    Review.decide!(@desk, @row.id, number: first, decision: "reject", ticket: quote.ticket, note: "该组仍将按约使用")
    assert_equal 2, @card.reload.remaining["pickup"]
    assert_equal 5000, channel_item["amount_cents"]
    approve("amount" => "40")
    @desk.update!(enabled: false)
    assert_raises(Catalog::Error) { @runner.run! }
    assert_equal "blocked", channel_item["issue"]
    assert_not channel_item["attempted"]
    assert_equal 0, @sent
  end

  test "auto unused requires fresh, independent evidence on both sides of approval" do
    purchase
    evidence = { payment_no: @row.payment_no, purchase_id: @row.id, reference: "policy", party: "user",
      no_dispute: true, no_complaint: true, no_compensation: true, no_anomaly: true }
    Request.evidence_reader = ->(_) { evidence }
    request_card
    assert_equal "auto_unused", channel_item["decision"]
    runner
    evidence[:no_dispute] = false
    assert_raises(Catalog::Error) { @runner.run! }
    assert_not channel_item["attempted"]
    assert @card.reload.refund_frozen?
    evidence[:no_dispute] = true
    refund_success
  ensure
    Request.evidence_reader = nil
  end

  test "zero paid restores actual spent points once without payment or cash records" do
    Setting.find_or_initialize_by(key: "points").update!(settings: { "cap" => 100 })
    grant_points(90000)
    purchase(points: true)
    assert_nil @row.payment_no
    request_card
    assert_equal "pass_benefit", channel_item["kind"]
    sign_in @desk
    get admins_tasks_path(desk: "aftercare", issue: "purchase", q: @number)
    assert_select "tbody tr", count: 1, text: /#{@row.number}/
    assert_not_includes css_select("tbody").text, @number
    link = css_select("tbody a").first["href"]
    assert_equal "pass-refund-#{@number}", URI(link).fragment
    get link
    assert_response :ok
    assert_not_includes css_select("body").text, @number
    assert_select "[id=?]", "pass-refund-#{@number}", text: /处理份额.*申请时间/m
    get admins_benefit_path("plan", @row, desk: "aftercare", review_number: @number, review_decision: "reject")
    assert_select "#sale-action", text: /#{@row.number}.*处理份额.*申请时间/m
    assert_select "#sale-action input[name='service_review[number]'][value=?]", @number
    assert_not_includes css_select("body").text, @number
    get admins_benefit_path("plan", @row, review_number: @number, review_decision: "approve")
    assert_not_includes css_select("body").text, @number
    assert_select "#service-review input[name='service_review[number]'][value=?]", @number
    assert_response :success
    assert_select "#service-review [name='service_review[amount]']", count: 0
    assert_select "#service-review [data-panel='3']", text: /仅退购卡权益/
    assert_not_includes css_select("#service-review").text, "待客服定额"
    changes = { "party" => "platform" }
    quote = Review.preview(@desk, @row.id, number: @number, changes: changes)
    Review.decide!(@desk, @row.id, number: @number, changes: changes, ticket: quote.ticket)
    assert_equal "succeeded", channel_item["status"]
    assert_nil channel_item["amount_cents"]
    assert_equal "none", @row.refund_status
    assert_equal 90000, @buyer.reload.points
    assert_raises(Catalog::Error) { request_card }
  end

  test "unresolved transfer prevents the next approval, closed releases only this share" do
    purchase
    request_card("revoke_groups", 9000, { "pickup" => 2 })
    first = @number
    approve
    send_once
    request_card("keep", 3500)
    second = @number
    assert_raises(Catalog::Error) { approve("amount" => "35") }
    @number = first
    notice(receipt("CLOSED"))
    assert_response :success
    assert_equal "failed", channel_item["status"]
    assert_equal 2, @card.reload.remaining["pickup"]
    @number = second
    assert_equal "requested", channel_item["status"]
    assert_equal 3500, channel_item["amount_cents"]
    approve("amount" => "35")
  end

  test "a real redemption leaves the other two visits usable, a once-used card cannot restock" do
    purchase
    appointment = booked(card: @card)
    assert_raises(Catalog::Error) { request_card }
    travel_to @at
    confirmed(appointment)
    as_worker { verify(appointment, read_code(appointment)) }
    assert_raises(Catalog::Error) { request_card }
    travel 4.hours
    as_worker { Appointments::Completion.submit!(@session, appointment.id, **current(appointment.reload)) }
    Appointments::Completion.confirm!(@a, appointment.id, version: appointment.reload.lock_version)
    request_card("revoke_groups", 9000, { "pickup" => 2 })
    assert_raises(Catalog::Error) { Appointments::PassReturn.preview(@a, appointment.id) }
    assert_equal({ "office" => 2, "pickup" => 0 }, @card.reload.remaining)
    approve
    refund_success
    assert_equal 2, @card.reload.remaining.fetch("office")
    proof = Appointments::PassReturn.preview(@a, appointment.id)
    claim = Appointments::PassReturn.request!(@a, appointment.id, ticket: proof["ticket"], reason: "与客服核对履约")
    assert_raises(Catalog::Error) { request_card }
    quote = Appointments::PassReturnReview.preview(@desk, appointment.id, number: claim["number"])
    Appointments::PassReturnReview.decide!(@desk, appointment.id, number: claim["number"], ticket: quote.ticket)
    @reference = @reference.succ
    request_card("void", 81000)
    assert @preview.dig("card", "used")
    approve
    refund_success
    assert_equal "retired", @row.state
    assert_equal 1, @plan.allocations.count
    assert_equal 0, @card.reload.remaining.values.sum
  end

  test "other appointments can settle and start while selected shares remain held" do
    purchase
    request_card("revoke_groups", 9000, { "pickup" => 2 })
    appointment = booked(card: @card)
    travel_to @at
    confirmed(appointment)
    as_worker { assert_equal :started, verify(appointment, read_code(appointment)) }
    assert_equal 2, @card.reload.remaining["office"]
    assert_equal "held", @card.pass_entries.find_by!(kind: "refund").state
    assert_equal "in_service", appointment.reload.status
  end

  test "adjusted group counts are repriced by the server and an obsolete quote cannot approve" do
    purchase
    request_card("revoke_groups", nil, { "pickup" => 2 })
    options = { number: @number, changes: { "party" => "user" } }
    original = Review.preview(@desk, @row.id, **options)
    changes = options[:changes].merge("card_action" => "revoke_groups", "units_1" => "1")
    recalculated = Review.preview(@desk, @row.id, number: @number, changes: changes)
    assert_equal 4500, recalculated.actions["amount_cents"]
    assert_raises(Catalog::Error) do
      Review.decide!(@desk, @row.id, number: @number, changes: changes, ticket: original.ticket, note: "核对一次")
    end
    assert_raises(Catalog::Error) do
      Review.decide!(@desk, @row.id, number: @number, changes: changes, ticket: recalculated.ticket)
    end
    assert_equal 0, @card.reload.remaining["pickup"]
    approve(changes)
    assert_equal 1, @card.reload.remaining["pickup"]
    refund_success
    assert_equal 1, @card.reload.remaining["pickup"]
    assert_equal 4500, @row.refunded
  end

  test "an excessive request does not convert a selected group into an exit until the reviewer proposes full payment" do
    purchase
    request_card("revoke_groups", 95000, { "pickup" => 2 })
    assert_equal [ 95000, 90000, 9000, 9000 ], @preview["cash"].values_at("requested_cents", "ceiling_cents", "reference_cents", "suggested_cents")
    assert_equal 90000, channel_item["amount_cents"]
    assert_not @card.reload.refund_frozen?
    assert_equal 3, @card.remaining.fetch("office")
    changes = { "party" => "user", "amount" => "900" }
    full = Review.preview(@desk, @row.id, number: @number, changes: changes)
    assert_equal "void", full.basis.dig("card", "action")
    assert full.basis["adjusted_shares"]
    assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, number: @number, changes: changes, ticket: full.ticket) }
    assert_not @card.reload.refund_frozen?
    approve(changes)
    assert @card.reload.refund_frozen?
    assert_equal 0, @card.remaining.values.sum
    refund_success
    assert_equal "refunded", @card.reload.status
  end

  test "missing unequal group valuation needs a reason and a manual amount" do
    purchase(missing: true)
    request_card("revoke_groups", 8000, { "pickup" => 2 })
    assert_nil @preview.dig("cash", "reference_cents")
    assert_equal [ "陪诊" ], @preview.dig("card", "missing")
    assert_raises(Catalog::Error) { approve }
    approve("amount" => "80")
    refund_success
  end

  test "confirmed terminal failure may be linked once by an authorized reviewer, never resubmitted" do
    purchase
    request_card
    approve
    send_once
    notice(receipt("CLOSED"))
    args = { number: @number, decision: "reapply" }
    assert_receipt_progress "reapply"
    q = Review.preview(@desk, @row.id, **args)
    replacement = Review.decide!(@desk, @row.id, **args, ticket: q.ticket, note: "原渠道确认终止，按原申请另提")
    assert_not_equal @number, replacement["refund_no"]
    assert_equal "requested", replacement["status"]
    assert_equal @number, replacement["previous_refund_no"]
    assert_receipt_progress
    assert_equal "failed", channel_item["status"]
    assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, **args, ticket: q.ticket, note: "重复操作") }
    assert_equal 1, @sent
  end

  test "signed mismatch and duplicate success never reissue the coupon or debit a second grant" do
    purchase(discount: 3000)
    request_card
    approve
    send_once
    lookup { receipt("SUCCESS", cash: @amount).merge("transaction_id" => "900001") }
    assert_raises(Payments::InvalidResult) { @runner.run! }
    assert_equal "mismatch", channel_item["issue"]
    assert_equal 0, @row.refunded
    assert_equal "used", @coupon.reload.status
    notice(receipt("SUCCESS", cash: @amount))
    notice(receipt("SUCCESS", cash: @amount))
    assert_equal "succeeded", channel_item["status"]
    assert_empty channel_item["follow_up"]
    assert_equal 1, @coupon.marketing_events.where(action: "return").count
    assert_equal 1, PointOperation.where(user: @buyer, kind: "revoke").count
    assert_equal 1, @sent
  end

  test "later coupon conflict leaves successful cash in place until a scoped benefit retry" do
    purchase(discount: 3000)
    request_card
    approve
    send_once
    @coupon.reload.update!(order_number: "subsequent")
    notice(receipt("SUCCESS", cash: @amount))
    assert_equal "succeeded", channel_item["status"]
    assert_equal [ "coupon" ], channel_item["follow_up"].keys
    assert_receipt_progress "restore"
    check_receipt_link("remedies", "purchase", @number, "pass-refund-#{@number}")
    @coupon.update!(order_number: @row.number)
    args = { number: @number, decision: "retry" }
    q = Review.preview(@desk, @row.id, **args)
    Review.decide!(@desk, @row.id, **args, ticket: q.ticket)
    assert_empty channel_item["follow_up"]
    assert_equal "available", @coupon.reload.status
    assert_receipt_progress
    assert_equal 1, PointOperation.where(user: @buyer, kind: "revoke").count
    assert_equal 1, @sent
  end

  test "amount-based qualification changes only on receipt and new independent qualification wins" do
    levels = %w[silver gold diamond].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[银卡 金卡 钻石卡][i], "enabled" => true, "rank" => i + 1, "auto" => true,
        "count" => i + 1, "amount" => (i + 1) * 100000, "plan" => code, "price" => (i + 1) * 3900 }
    end
    Memberships::Rules.publish!(actor: @admin, version: 0, basis: "amount", mode: "difference", levels: levels, reason: "按消费升级")
    purchase(price: 200000, combo: false)
    request_card("void", 195000)
    approve
    assert_equal "basic", @quote.actions["level"]
    assert_equal "gold", Memberships::Account.read(@buyer).level["code"]
    send_once
    Memberships::Account.write(@buyer, actor: @admin, action: :gift) do |a|
      a.gift!(code: "diamond", reason: "独立活动获赠资格", expected: a.revision, key: "later")
    end
    notice(receipt("SUCCESS", cash: @amount))
    assert_equal "succeeded", channel_item["status"]
    assert_equal [ "level" ], channel_item["follow_up"].keys
    assert_equal "gift", Memberships::Account.read(@buyer).current["source"]
    assert_equal 5000, Memberships::Account.read(@buyer).progress["amount"]
    assert_equal 50, @buyer.reload.points
  end

  test "stock and individual limits only reopen when an unused pass is fully refunded" do
    purchase
    @plan.update!(stock: 1, per_user: 1)
    request_card("void", 89000)
    assert_raises(Marketing::Error) { @plan.check_capacity!(@buyer) }
    approve
    refund_success
    assert_raises(Marketing::Error) { @plan.check_capacity!(@buyer) }
    request_card("keep", 1000)
    @reference = @reference.succ
    approve("amount" => "10")
    refund_success
    @plan.check_capacity!(@buyer)
    assert_equal 0, @plan.allocations.where(user: @buyer).count
    assert_not @card.reload.refund_pending?
    assert_equal "refunded", @card.status
  end

  test "same channel id on a second application remains reserved and stale expiry is not automatic" do
    purchase
    travel 31.days
    @a, @b = @apps.map do |app|
      identity = UserApp.for_app(app).find_by!(user: @buyer)
      Patients::Session.new(app: app, token: MiniProgramSession.issue!(identity)[:token])
    end
    request_card("keep", 1400)
    approve("amount" => "14")
    refund_success
    request_card("keep", 1200)
    assert @preview.dig("card", "expired")
    approve("amount" => "12")
    assert_raises(Payments::InvalidResult) { send_once }
    assert_equal "processing", channel_item["status"]
    assert_equal "mismatch", channel_item["issue"]
    assert_equal 1400, @row.refunded
    assert_equal 1200, @row.pending_refunds.sole["amount_cents"]
  end

  def reserved_last_pass
    grant_points(1700)
    purchase(price: 18000, stock: 1, points: true, discount: 1000, pay: false)
    assert_equal 15300, @row.payable
    assert_equal 1700, Points::Book.read(@buyer).held
    assert_equal "held", @coupon.reload.state
  end

  def assert_pass_under_review(evidence)
    assert_equal "reserved", @row.reload.state
    assert_equal evidence, @row.payment
    assert_nil @row.pass_card
    assert_equal 1, @plan.allocations.count
    assert_raises(Marketing::Error) { Marketing::Passes.price(offer: @plan, user: @other) }
    assert_equal "held", @coupon.reload.state
    assert_equal 1700, Points::Book.read(@buyer).held
    assert_not @row.marketing_events.exists?(action: "settle")
    assert_receipt_progress "check"
  end

  %w[CLOSED REVOKED PAYERROR].each do |state|
    test "disputed pass payment keeps the last unit, coupon and points after #{state}" do
      reserved_last_pass
      result = data(@row)
      result["amount"]["payer_total"] = 15200
      notify(@row, result)
      assert_response :success
      evidence = @row.reload.payment.deep_dup
      assert_equal [ "cash", @transaction, 15200 ], evidence.values_at("issue", "transaction_no", "paid_cents")
      travel 31.minutes
      stub_query(@row) { data(@row, state: state) }
      assert_raises(Payments::InvalidResult) { Payments.new.query(@row.payment_no) }
      assert_pass_under_review(evidence)
      notify(@row, result)
      assert_response :success
      assert_pass_under_review(evidence)
    end
  end

  test "disputed pass payment time cannot be replaced by a second success or a closure" do
    reserved_last_pass
    on_time = data(@row)
    travel 31.minutes
    notify(@row, data(@row))
    assert_response :success
    evidence = @row.reload.payment.deep_dup
    assert_equal "time", evidence["issue"]
    notify(@row, on_time)
    assert_not response.successful?
    assert_pass_under_review(evidence)
    stub_query(@row) { data(@row, state: "CLOSED") }
    assert_raises(Payments::InvalidResult) { Payments.new.query(@row.payment_no) }
    assert_pass_under_review(evidence)
  end

  test "confirmed unpaid pass releases once and a late receipt cannot reclaim sold capacity" do
    reserved_last_pass
    result = data(@row)
    travel 31.minutes
    stub_query(@row) { data(@row, state: "CLOSED") }
    2.times { Payments.new.query(@row.payment_no) }
    assert_equal "closed", @row.reload.state
    assert_equal 0, @plan.allocations.count
    assert_equal "available", @coupon.reload.state
    assert_equal 0, Points::Book.read(@buyer).held
    other = Marketing::Passes.reserve!(offer: @plan, user: @other, app: @mini_program, number: BusinessNumber.generate,
      version: @plan.lock_version, expected: Marketing::Passes.price(offer: @plan, user: @other), deadline: 30.minutes.from_now)
    2.times do
      notify(@row, result)
      assert_response :success
      assert_equal "closed", @row.reload.state
      assert_equal [ "late", @transaction, 15300 ], @row.payment.values_at("issue", "transaction_no", "paid_cents")
      assert_nil @row.pass_card
      assert_equal other, @plan.allocations.sole
      assert_equal "available", @coupon.reload.state
      assert_equal 0, Points::Book.read(@buyer).held
      assert_receipt_progress "check"
    end
  end

  test "only an overdue attempted purchase needs a payment check before card issuance" do
    purchase(pay: false)
    assert_receipt_progress
    sign_in @desk
    get admins_benefit_path("plan", @row.id, desk: "collections")
    assert_response :not_found
    travel 31.minutes
    assert_receipt_progress "query"
    link = check_receipt_link("collections", "purchase", @row.payment_no, "pass-payment")
    assert_includes response.body, "付款期限已过"
    assert_select "#pass-usage", text: /尚未发卡/
    assert_equal %w[3 — — — 2 — — —], css_select("#pass-usage dd").map(&:text)
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @other.id ]))
    get link
    assert_response :not_found
    assert_receipt_progress
  end

  test "unknown payment prevents a second checkout, wrong notification never changes a successful sale" do
    purchase
    notify(@row, data(@row).merge("transaction_id" => "420000000000000009999"))
    assert_not response.successful?
    assert_equal "invalid", @row.reload.payment["issue"]
    assert_raises(Catalog::Error) { request_card }
    assert_receipt_progress "check"
    check_receipt_link("collections", "purchase", @row.payment_no, "pass-payment")
    assert_raises(Marketing::Denied) { PassSales::Checkout.new(@a, http: HttpConnection).checkout!(@row.id) }
    assert_equal 1, PassCard.where(pass_purchase: @row).count
  end
end
