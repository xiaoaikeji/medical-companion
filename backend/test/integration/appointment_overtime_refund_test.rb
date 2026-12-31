require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol].each do |file|
  require_relative "../support/#{file}"
end

require_relative "../support/appointment_service"

class AppointmentOvertimeRefundTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Flow = Appointments::Completion

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
  end

  Intake = Appointments::OvertimeRefund
  Review = Appointments::OvertimeRefundReview

  test "refund review and replay lock the booking, payer and claimant bindings before the buyer" do
    applicant = App.create!(provider: "wechat", appid: "wx#{SecureRandom.hex(8)}", status: "active")
    other = App.create!(provider: "wechat", appid: "wx#{SecureRandom.hex(8)}", status: "active")
    claimant = appointment_session(applicant, @buyer)
    appointment_session(other, @buyer)
    serving(cash: true)
    origin = @identity.id
    @first = reserve
    @mini_program = @apps.last
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @identity.update!(last_sign_in_at: Time.current)
    @pay = Appointments::Payment.new(@b)
    settle(@first, setup: false)
    travel_to @first.scheduled_at
    enter(@first)
    travel 60.minutes
    finish(@first)
    submit_end

    ids = [ origin, @identity.id, UserApp.for_app(applicant).find_by!(user: @buyer).id ].sort
    plan = assert_binding_order(ids, "UPDATE") do
      Intake.preview(claimant, @row.id, segment: @first.id, requested_cents: 3500)
    end
    args = { segment: @first.id, ticket: plan["ticket"], reason: "核实本次服务" }
    number = Intake.request!(claimant, @row.id, **args).fetch("refund_no")
    edits = { "party" => "platform", "commission" => "20" }
    approval = audit(@first, number, changes: edits)
    assert_binding_order(ids, "SHARE") do
      decide(@first, number, approval, changes: edits, note: "核实本次服务情况")
    end
    replay = assert_binding_order(ids, "UPDATE") { Intake.request!(claimant, @row.id, **args) }
    assert_equal number, replay.fetch("refund_no")
    assert_equal [ "approved", 3500 ], @first.reload.overtime_refunds.sole.values_at("status", "amount_cents")
    assert_equal 1500, estimate(@first, 3500)["ceiling_cents"]
    assert_equal [ 29800, 0, 0 ], [ @row.reload.paid, @row.refunded, @first.refunded ]
  end

  test "a binding replacement between the scoped read and the buyer lock invalidates the review" do
    used
    number = submit_claim(@first, estimate(@first, 1500))
    plan = audit(@first, number)
    binding = UserApp.for_app(@apps.last).find_by!(user: @buyer)
    swapped = false
    observer = lambda do |*args|
      if !swapped && args.last[:sql].match?(/FROM "user_apps" .*FOR SHARE/)
        swapped = true
        UserApp.where(id: binding.id).delete_all
        UserApp.create!(app: @apps.last, user: @buyer, openid: SecureRandom.hex)
      end
    end
    error = assert_raises(Catalog::Error) do
      ActiveSupport::Notifications.subscribed(observer, "sql.active_record") { decide(@first, number, plan) }
    end
    assert swapped
    assert_match(/账号已变化/, error.message)
    assert_equal binding.id, UserApp.for_app(@apps.last).find_by!(user: @buyer).id
    assert_equal "requested", @first.reload.overtime_refunds.sole["status"]
    assert_equal 0, @first.refunded
  end

  test "each confirmed segment has its own cash limit, purpose, review and commission" do
    split
    original = @row.reload.attributes.slice("status", "payment", "paid", "refund", "completed_at")
    assert_equal 29800, @row.paid
    assert_equal 60, ledger.minutes
    plan = estimate(@first)
    assert_equal [ 5000, 3500, "agreed" ], plan.values_at("amount_cents", "suggested_cents", "basis")
    assert_empty @first.reload.refund_items
    assert_raises(Catalog::Error) { submit_claim(@last, plan) }
    assert_raises(Patients::Denied) { Intake.preview(@c, @row.id, segment: @first.id) }
    assert_raises(Patients::Denied) { Intake.preview(@desk, @row.id, segment: @first.id) }
    number = submit_claim(@first, plan)
    assert_equal number, submit_claim(@first, plan)
    assert_equal number, Intake.history(@a, @row.id, segment: @first.id).sole["refund_no"]
    assert_raises(Catalog::Error) { estimate(@first, 1) }
    other = submit_claim(@last, estimate(@last, 1))
    assert_equal 5000, @last.reload.overtime_refunds.sole["amount_cents"]
    assert_raises(Catalog::Error) { audit(@last, number) }
    assert_raises(Catalog::Error) { audit(@last, other, decision: "reject") }
    assert_raises(Catalog::Error) { audit(@last, other, changes: { "amount" => "1" }) }
    args = { "amount" => "30.01", "party" => "user", "commission" => "19" }
    quote = audit(@first, number, changes: args)
    assert_equal 5000, quote.basis.dig("cash", "ceiling_cents")
    assert_equal 2000, quote.basis.dig("commission", "cap")
    assert_raises(Catalog::Error) { decide(@first, number, quote, changes: args) }
    assert_raises(Catalog::Error) { decide(@first, number, quote, changes: args.merge("amount" => "31"), note: "金额变化") }
    result = decide(@first, number, quote, changes: args, note: "按本段双方协商调整")
    assert_equal 3001, result["amount_cents"]
    assert_equal 1900, result.dig("approval", "actions", "commission_cents")
    assert_equal 1999, estimate(@first, 2800)["suggested_cents"]
    assert_raises(Catalog::Error) { decide(@first, number, quote, changes: args) }
    assert_equal 5000, decide(@last, other, audit(@last, other))["amount_cents"]
    assert_nil @last.reload.details["commission"]
    assert_equal 0, @first.reload.refunded + @last.refunded
    assert_equal 2000, @first.details.dig("commission", "cents")
    assert_equal 9500, @row.reload.details.dig("commission", "cents")
    assert_equal original, @row.attributes.slice(*original.keys)
    assert_equal 60, ledger.minutes
    assert_not_includes @first.refund.to_s, "本段双方"
    assert_not_includes Log.where(target_id: @row.id, target_type: "Order").pluck(:details).to_s, "本段双方"
    @first.overtime_refunds.first["amount_cents"] = 1
    assert_not @first.save
    assert_raises(Catalog::Error) { Appointments::ServiceRefundReview.preview(@desk, @row.id, number: number) }
    assert_raises(Payments::InvalidResult) { Appointments::RefundReceipt.new(@last, other) }
  end

  test "verified unused cancellation can be requested independently without shifting time" do
    serving
    first = settle(reserve)
    last = settle(reserve, setup: false)
    assert_raises(Catalog::Error) { estimate(last) }
    assert_raises(Catalog::Error) { review(first, "unused") }
    review(last, "unused")
    stamp = first.scheduled_at
    number = submit_claim(last, estimate(last))
    assert_equal "approved", decide(last, number, audit(last, number))["status"]
    assert_equal stamp, first.reload.scheduled_at
    assert_equal stamp + 60.minutes, ledger.expected_end
    assert_equal "in_service", @row.status
    assert_empty first.refund_items
  end

  test "unknown payment result holds only this segment and a stale preview cannot commit" do
    used
    prior = { "kind" => "overtime", "applicant_id" => @buyer.id, "status" => "unknown", "amount_cents" => 900,
      "transaction_no" => @first.payment["transaction_no"], "payment_no" => @first.payment_no, "refund_no" => Payments.generate_number }
    @first.update!(refund_status: "processing", refund: { "items" => [ prior ] })
    number = submit_claim(@first, estimate(@first, 6000))
    old = audit(@first, number)
    assert_equal 4100, old.actions["amount_cents"]
    assert_equal 6000, old.basis.dig("cash", "requested_cents")
    assert_raises(Catalog::Error) { decide(@first, number, old) }
    snapshot = @first.reload.refund.deep_dup
    snapshot["items"].first.merge!("status" => "succeeded", "payer_refund_cents" => 850)
    @first.update_columns(refund: snapshot, refunded: 900)
    assert_raises(Catalog::Error) { decide(@first, number, old) }
    assert_raises(Catalog::Error) { audit(@first, number, changes: { "amount" => "41.01" }) }
    assert_equal 4100, decide(@first, number, audit(@first, number))["amount_cents"]
    assert_equal 900, @first.reload.refunded
    assert_equal "succeeded", @first.refund_items.first["status"]
  end

  test "two requests and a complaint pause once, rejection releases only this reservation" do
    used
    travel 2.hours
    one = submit_claim(@first, estimate(@first, 1500))
    remaining = @row.reload.fulfillment["completion_remaining_seconds"]
    assert_equal 22.hours.to_i, remaining
    old = audit(@first, one)
    two = submit_claim(@first, estimate(@first, 500))
    assert_raises(Catalog::Error) { decide(@first, one, old) }
    assert_equal 4500, audit(@first, one).basis.dig("cash", "ceiling_cents")
    travel 1.hour
    reject(@first, one)
    assert_equal 4500, estimate(@first)["amount_cents"]
    change_case("complaints", "one", "submitted_at")
    reject(@first, two)
    assert_equal "none", @first.reload.refund_status
    assert_equal [ "complaints" ], @row.reload.fulfillment["completion_blocks"]
    change_case("complaints", "one", "closed_at")
    assert_equal Time.current + remaining, Time.zone.iso8601(@row.fulfillment["completion_due_at"])
  end

  test "commission and logs are scoped and failures roll back each transition" do
    used
    confirm
    @first.reload
    assert_equal "pending", @first.details.dig("commission", "status")
    assert_raises(Catalog::Error) { estimate(@first, 0) }
    cash = estimate(@first)
    assert_nil cash["suggested_cents"]
    fail_log("extra_refund") { submit_claim(@first, cash) }
    assert_empty @first.reload.refund_items
    number = submit_claim(@first, cash)
    assert_equal "paused", @first.reload.details.dig("commission", "status")
    assert_raises(Catalog::Error) { decide(@first, number, audit(@first, number)) }
    test_plan = audit(@first, number, decision: "reject")
    fail_log("extra_rejected") { decide(@first, number, test_plan, decision: "reject", note: "已核实") }
    assert_equal "requested", @first.reload.overtime_refunds.sole["status"]
    reject(@first, number)
    assert_equal "pending", @first.reload.details.dig("commission", "status")
    assert_equal "completed", @row.reload.status
  end

  test "missing findings receipts and revoked staff block writes" do
    split
    number = submit_claim(@first, estimate(@first, 3500))
    quote = audit(@first, number)
    operator = create_authorized_admin!(username: "other_review", role: "operator")
    assert_raises(Catalog::Error) { Review.decide!(operator, @row.id, segment: @first.id, number: number, ticket: quote.ticket) }
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { decide(@first, number, quote) }
    @desk.update!(enabled: true)
    @first.reload.update!(payment: @first.payment.merge("issue" => "cash"))
    assert_raises(Catalog::Error) { decide(@first, number, quote) }
    @first.update!(payment: @first.payment.except("issue"), details: @first.details.except("extra_review"))
    assert_raises(Catalog::Error) { audit(@first, number) }
  end

  test "fresh receipt, application scope, segment complaint and commission each gate the signed plan" do
    used
    number = submit_claim(@first, estimate(@first, 2000))
    args = { "party" => "platform" }
    quote = audit(@first, number, changes: args)
    assert_equal 5000, quote.actions["commission_cents"]
    setting = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    access = setting.settings
    setting.update!(settings: access.merge("app_ids" => [ @apps.last.id ]))
    assert_raises(Patients::Denied) { decide(@first, number, quote, changes: args) }
    setting.update!(settings: access)
    assert_raises(Catalog::Error) { audit(@first, number, changes: args.merge("commission" => "50.01")) }
    @first.reload.update!(details: @first.details.merge("complaints" => [ { "submitted_at" => Time.current.iso8601(6) } ]))
    assert_raises(Catalog::Error) { decide(@first, number, quote, changes: args) }
    assert_equal "review", audit(@first, number, changes: args).actions["commission_action"]
    @first.reload.update!(details: @first.details.except("complaints").merge("assignment" => { "handover" => { "status" => "manual" } }))
    assert_equal "review", audit(@first, number, changes: args).actions["commission_action"]
    assert_raises(Catalog::Error) { audit(@first, number, changes: args.merge("commission" => "10")) }
    @first.reload.update!(details: @first.details.except("assignment"))
    fresh = audit(@first, number, changes: args)
    fail_log("extra_approved") { decide(@first, number, fresh, changes: args) }
    assert_equal "requested", @first.reload.overtime_refunds.sole["status"]
    UserApp.find(@first.overtime_refunds.sole["identity_id"]).update_column(:status, "disabled")
    assert_raises(Catalog::Error) { decide(@first, number, fresh, changes: args) }
  end

  test "a partial finding is a net reference, not a transfer or a second reservation" do
    split
    one = submit_claim(@first, estimate(@first, 1000))
    cash = estimate(@first)
    assert_equal [ 4000, 2500, 1000 ], cash.values_at("amount_cents", "suggested_cents", "reserved_cents")
    two = submit_claim(@first, cash)
    args = { "party" => "user" }
    second = audit(@first, two, changes: args)
    assert_equal 2500, second.actions["amount_cents"]
    assert_equal 2500, decide(@first, two, second, changes: args)["amount_cents"]
    assert_equal 1500, estimate(@first)["ceiling_cents"]
    assert_nil estimate(@first)["suggested_cents"]
    assert_raises(Catalog::Error) { audit(@first, one, changes: args.merge("commission" => "12")) }
    assert_equal 0, @first.reload.refunded
    assert_empty @last.reload.refund_items
    assert_equal 3500, @first.details.dig("extra_review", "refund_target")
    assert_equal 0, @row.reload.refunded
  end

  test "manual amounts require fresh cents, paid commission remains a proposal" do
    used
    confirm
    travel 3.days
    assert_equal :paid, AppointmentCommissionWorker.new.perform(@first.id)
    @first.reload
    number = submit_claim(@first, estimate(@first))
    [ "", "0", "0.001", "-0.01", "50.01" ].each do |amount|
      assert_raises(Catalog::Error) { audit(@first, number, changes: { "amount" => amount }) }
    end
    edits = { "amount" => "0.01", "party" => "platform", "commission" => "30" }
    preview = audit(@first, number, changes: edits)
    assert_equal "proposal", preview.actions["commission_action"]
    assert_raises(Catalog::Error) { decide(@first, number, preview, changes: edits) }
    decide(@first, number, preview, changes: edits, note: "本段另核已到账佣金")
    assert_equal 4999, estimate(@first)["ceiling_cents"]
    assert_equal [ "paid", 5000 ], @first.reload.details["commission"].values_at("status", "cents")
  end

  test "one segment three origins reprice review and read only finance links" do
    split
    number = submit_claim(@first, estimate(@first, 3500))
    other = submit_claim(@last, estimate(@last))
    sign_in @desk
    args = { extra_number: number, segment: @first.id, extra_decision: "approve" }
    contexts = [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ]
    contexts.each do |origin|
      get admins_orders_path(origin.merge(extra: "requested", q: @first.order_no))
      assert_response :ok
      assert_includes response.body, @row.order_no
      get admins_order_path(@row, origin.merge(args))
      assert_response :ok
      assert_select "#extra-review", count: 1
      assert_select "#overtime.gap-3 > section.card > .card-header", text: /加时与补款/
      assert_select "#overtime > section.card > details.card-body > summary", text: /加时记录/
      # The desk can coordinate this segment and it has both commission and a refund.
      segment = "#extra-#{@first.id}"
      assert_select segment, count: 1
      assert_select "#commission-#{@first.id}", count: 1
      assert_select "#extra-refund-#{number}", count: 1
      cards = css_select("#overtime > #{segment}.gap-3 > section.card")
      assert_equal [ nil, "commission-#{@first.id}", "extra-refund-#{number}" ], cards.map { |card| card["id"] }
      assert_equal [ "第 1 段 · 60 分钟", "第 1 段佣金", "第 1 段 · 加时退款" ],
        cards.map { |card| card.at_css(".card-header > .card-title")&.text&.strip }
      assert_select "#extra-review [aria-label='查看责任归属说明'][data-bs-toggle='tooltip'][title*='本段佣金']"
      assert_select "#extra-review .bg-gray-50", text: /本段实付/
      assert_select "#extra-review .form-hint [data-suggestion='35']"
      assert_select "#extra-review [data-panel]", count: 3
      assert_select "#extra-review input[name='extra_review[amount]'][value='35']"
      assert_select "#extra-refund-#{other} button", text: /驳回/, count: 0
      assert_select "#extra-refund-#{number} a[href*='refund_records']", count: 0
    end
    get admins_refund_records_path
    assert_response :forbidden
    context = contexts.last.merge(page: 2, extra: "requested")
    url = overtime_refund_review_admins_order_path(@row, context)
    form = { number: number, segment: @first.id, decision: "approve", party: "user", amount: "30", review_note: "按现场复核调整" }
    post url, params: { extra_review: form.merge(amount: "50.01"), recalculate: "1" }
    assert_response :unprocessable_content
    assert_select "#extra-review input[name='extra_review[amount]'][value='50.01']"
    post url, params: { extra_review: form, recalculate: "1" }
    assert_response :ok
    form[:ticket] = css_select("#extra-review input[name='extra_review[ticket]']").first["value"]
    post url, params: { extra_review: form, confirm_review: "1" }
    assert_redirected_to admins_order_path(@row, context.merge(anchor: "extra-refund-#{number}"))
    assert_equal 3000, @first.reload.overtime_refunds.sole["amount_cents"]
    post url, params: { extra_review: form, confirm_review: "1" }
    assert_response :unprocessable_content
    assert_equal 1, Log.where(action: "appointment.extra_approved").count
    sign_in create_authorized_admin!(username: "finance")
    get admins_refund_records_path(q: @row.order_no)
    assert_response :ok
    assert_includes response.body, "核准待出款"
    assert_not_includes response.body, "按现场复核调整"
    assert_not_includes response.body, "请核实本段陪同安排"
    assert_select "a[href=?]", admins_order_path(@row, anchor: "extra-refund-#{number}")
    get admins_payment_records_path(q: @first.order_no)
    assert_response :ok
    assert_includes response.body, "核准待出款"
    assert_select "a[href=?]", admins_order_path(@row, anchor: "extra-#{@first.id}")
  end

  test "only a confirmed current segment plan is approved, including zero rather than blank commission" do
    split
    number = submit_claim(@first, estimate(@first, 3500))
    other = submit_claim(@last, estimate(@last))
    sign_in @desk
    url = overtime_refund_review_admins_order_path(@row)
    form = { number: number, segment: @first.id, decision: "approve", party: "platform", amount: "36", review_note: "核定本段" }
    post url, params: { extra_review: form.merge(commission: "20.01"), recalculate: "1" }
    assert_response :unprocessable_content
    assert_select "#extra-review form[data-review-step='2']" do
      assert_select "input#extra_review_amount[value='36']"
      assert_select "option[value='platform'][selected]"
      assert_select "input#extra_review_commission[value='20.01']"
      assert_select "[data-admin-submit][disabled]"
    end
    post url, params: { extra_review: form, recalculate: "1" }
    assert_response :ok
    assert_select "#extra-review [data-panel='3'] [data-over-request]", text: /多退 1 元/
    assert_select "#extra-review [data-panel='3']", text: /保留 20 元/
    ticket = css_select("#extra_review_ticket").sole["value"]
    post url, params: { extra_review: form.merge(ticket: ticket) }
    assert_response :unprocessable_content
    [ { commission: "20" }, { commission: "0" }, { segment: @last.id, number: other } ].each do |edit|
      post url, params: { extra_review: form.merge(ticket: ticket).merge(edit), confirm_review: "1" }
      assert_response :unprocessable_content
    end
    form[:commission] = "0"
    post url, params: { extra_review: form, recalculate: "1", confirm_review: "1" }
    assert_response :ok
    assert_select "#extra-review [data-panel='3']", text: /不保留佣金/
    form[:ticket] = css_select("#extra_review_ticket").sole["value"]
    post url, params: { extra_review: form.merge(review_note: ""), confirm_review: "1" }
    assert_response :unprocessable_content
    assert_select "#extra-review form[data-review-step='3'] textarea[required]"
    assert_equal "requested", @first.reload.overtime_refunds.sole["status"]
    assert_equal "requested", @last.reload.overtime_refunds.sole["status"]
    post url, params: { extra_review: form, confirm_review: "1" }
    assert_response :see_other
    approved = @first.reload.overtime_refunds.sole
    assert_equal [ "approved", 3600 ], approved.values_at("status", "amount_cents")
    assert_equal 0, approved.dig("approval", "actions", "commission_cents")
    assert_equal 0, @first.refunded
  end

  test "unused confirmation has fixed cash and no commission controls, rejection stays separate" do
    split
    number = submit_claim(@first, estimate(@first))
    other = submit_claim(@last, estimate(@last, 1))
    sign_in @desk
    get admins_order_path(@row, segment: @first.id, extra_number: number, extra_decision: "reject")
    assert_select "#extra-review textarea[required]"
    assert_select "#extra-review [data-panel]", count: 0
    get admins_order_path(@row, segment: @last.id, extra_number: other, extra_decision: "approve")
    assert_select "#extra-review form[data-review-step='1']" do
      assert_select "[data-panel]", count: 3
      assert_select "select", count: 0
      assert_select "input:not([type=hidden])", count: 1
      # The only visible control shows the unused segment's full 5000 cents and submits nothing.
      assert_select "input#extra-fixed-amount[type=text][disabled]:not([name])[value=?]", "50", count: 1
      assert_select "input#extra-fixed-amount + .input-group-text", text: "元"
      assert_select "[data-panel='1']", text: /须退清/
      assert_select "[data-panel='3']", text: /不计佣金/
      assert_select "input#extra_review_segment[value=?]", @last.id.to_s
    end
    form = { number: other, segment: @last.id, decision: "approve", ticket: css_select("#extra_review_ticket").sole["value"] }
    url = overtime_refund_review_admins_order_path(@row)
    post url, params: { extra_review: form.merge(amount: "0.01"), confirm_review: "1" }
    assert_response :unprocessable_content
    post url, params: { extra_review: form.merge(decision: "reject", review_note: "本次驳回") }
    assert_response :unprocessable_content
    assert_equal "requested", @last.reload.overtime_refunds.sole["status"]
    setting = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    setting.update!(settings: setting.settings.merge("app_ids" => [ @apps.last.id ]))
    post url, params: { extra_review: form, confirm_review: "1" }
    assert_response :not_found
    assert_equal "requested", @last.reload.overtime_refunds.sole["status"]
  end

  private

  def split
    serving(cash: true)
    @first = settle(reserve, setup: false)
    @last = settle(reserve, setup: false)
    travel_to @first.scheduled_at
    enter(@first)
    travel 10.minutes
    interrupt
    review(@last, "unused")
    review(@first, "partial")
    assert_raises(Catalog::Error) { estimate(@first) }
    resolve("extra", segment: @first.id, refund: "35", commission: "20")
    resolve("partial", refund: "0", commission: "95")
  end

  def used
    serving
    @first = settle(reserve)
    travel_to @first.scheduled_at
    enter(@first)
    travel 60.minutes
    finish(@first)
    submit_end
    @first.reload
  end

  def assert_binding_order(ids, mode)
    locks = []
    observer = lambda do |*args|
      payload = args.last
      sql = payload[:sql]
      next unless sql.match?(/FROM "(user_apps|users)" .*FOR (UPDATE|SHARE)/)

      locks << [ sql, payload[:binds].select { |bind| bind.name == "id" }.map(&:value_for_database) ]
    end
    result = ActiveSupport::Notifications.subscribed(observer, "sql.active_record") { yield }
    assert_match(/FROM "user_apps" .*ORDER BY "user_apps"."id" ASC.*FOR #{mode}/, locks.first.first)
    assert_equal ids, locks.first.last.sort
    assert locks.any? { |sql, _| sql.include?('FROM "users"') && sql.include?("FOR UPDATE") }
    result
  end

  def estimate(row, cents = nil) = Intake.preview(@a, @row.id, segment: row.id, requested_cents: cents)
  def submit_claim(row, plan)
    Intake.request!(@b, @row.id, segment: row.id, ticket: plan["ticket"], reason: "请核实本段陪同安排").fetch("refund_no")
  end

  def audit(row, number, **args) = Review.preview(@desk, @row.id, segment: row.id, number: number, **args)

  def decide(row, number, quote, **args)
    Review.decide!(@desk, @row.id, segment: row.id, number: number, ticket: quote.ticket, **args)
  end

  def reject(row, number)
    decide(row, number, audit(row, number, decision: "reject"), decision: "reject", note: "双方确认本段按约完成")
  end

  def submit_end(**args)
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload), **args) }
    @row.reload
  end

  def confirm = Flow.confirm!(@b, @row.id, version: version)

  def interrupt
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
  end

  def resolve(result, **params)
    Appointments::Completion.handle!(@desk, @row.id, version: version, decision: result, checks: %w[parties service],
      note: "已向双方核对实际情况", **params)
  end

  def change_case(group, key, field)
    @row.with_lock do
      ((@row.details[group] ||= {})[key] ||= {})[field] = Time.current.iso8601(6)
      @row.save!
      Flow.recheck!(@row.id)
    end
    @row.reload
  end

  def fail_log(action)
    callback = ->(log) { raise "log" if log.action == "appointment.#{action}" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { yield }
  ensure
    Log.skip_callback(:create, :before, callback)
  end
end
