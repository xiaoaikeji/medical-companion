require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class AppointmentPassReturnTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Flow = Appointments::Completion
  Request = Appointments::PassReturn
  Review = Appointments::PassReturnReview
  NOTE = "已核对本次服务范围"

  test "a pending pass return includes its level estimate and does not open a second membership task" do
    publish_levels
    complete
    claim
    sign_in @desk
    assert_equal "pending", @row.reload.details.dig("redemption", "level_review", "state")
    get admins_tasks_path
    assert_select "tbody tr", count: 1, text: /次卡退次/
    link = css_select("tbody a").first["href"]
    assert_equal "return-#{@number}", URI(link).fragment
    get link
    assert_select "#return-#{@number}"
    decide(estimate("reject"), decision: "reject", note: "本次已核销并履行")
    get admins_tasks_path
    assert_select "tbody tr", count: 0
  end

  test "restore the booked group and offset only the original completed redemption once" do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, settle_days: 3 })
    complete
    original = @row.attributes.slice("status", "checkout", "completed_at", "paid", "refund", "payment")
    history = @row.details
    dates = @card.reload.attributes.slice("activated_at", "expires_at")
    assert_equal 1, account.progress["count"]
    claim
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_raises(Catalog::Error) { Appointments::BenefitRequest.preview(@a, @row.id) }
    assert_raises(Catalog::Error) { Appointments::ServiceRefund.preview(@a, @row.id) }
    assert_raises(Marketing::Denied) { Marketing::Passes.return_use!(entry: @entry, review_actor: @desk) }
    quote = nil
    assert_no_difference [ "MembershipRecord.count", "MembershipEvent.count", "Log.count", "@row.reload.lock_version" ] do
      quote = estimate
      assert_equal 0, quote.basis["remaining"]
      assert_equal 0, quote.basis.dig("level", "proposal", "progress", "count")
    end
    result = decide(quote)
    assert_equal "succeeded", result["status"]
    assert_equal "returned", @entry.reload.state
    assert_equal({ "office" => 1 }, @card.reload.remaining)
    assert_equal dates, @card.attributes.slice("activated_at", "expires_at")
    assert_equal 0, account.progress["count"]
    assert_equal original, @row.reload.attributes.slice(*original.keys)
    assert_equal history, @row.details.except("redemption")
    assert_equal "recommended", @row.details.dig("redemption", "level_review", "state")
    assert_empty @row.refund_items
    assert_equal "succeeded", Request.history(@b, @row.id).sole["status"]
    assert_raises(Catalog::Error) { decide(quote) }
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_equal 1, MarketingEvent.where(action: "return_use", pass_entry: @entry).count
    assert_equal 1, account.records.where(number: "undo.#{@entry.id}", state: "success").count
    assert_raises(ActiveRecord::RecordInvalid) { @row.update!(details: history) }
    travel 3.days
    assert_equal :paid, AppointmentCommissionWorker.new.perform(@row.id)
    assert_equal 23840, @worker.reload.balance
  end

  test "gifted to the person booking for family, neither buyer nor patient receives a reversal" do
    original = pass_card.pass_purchase
    purchase = PassPurchase.create!(user: @other, app: @apps.first, marketing_offer: original.marketing_offer,
      number: SecureRandom.hex, paid: 18000, paid_at: Time.current, state: "paid", snapshot: original.snapshot.merge("gift" => true))
    card = PassCard.create!(pass_purchase: purchase, holder: @other, activate_by: @at + 2.days)
    token = Marketing::Passes.gift!(card: card, user: @other, number: "friend", deadline: 1.hour.from_now)
    Marketing::Passes.receive!(token: token, user: @buyer)
    complete(card.reload)
    proof = Request.preview(@a, @row.id).fetch("ticket")
    assert_raises(Patients::Denied) { Request.request!(@c, @row.id, ticket: proof, reason: NOTE) }
    assert_raises(Patients::Denied) { Request.preview(@desk, @row.id) }
    assert_raises(Patients::Denied) { Request.history(@session, @row.id) }
    claim
    assert_no_difference [ "PointOperation.count", "Order.count", "MembershipRecord.where(user: @other).count" ] do
      assert decide(estimate)["gift"]
    end
    assert_equal 0, account.progress["count"]
    assert_equal 18000, purchase.reload.paid
    assert_equal @buyer, card.reload.holder
  end

  test "keep, recommended and manual choices require a fresh quote and protected reasons" do
    publish_levels
    complete
    claim
    old = estimate
    assert_equal "basic", old.basis.dig("level", "proposal", "target")
    assert_raises(Catalog::Error) { decide(old, changes: { "choice" => "keep" }) }
    assert_raises(Catalog::Error) { decide(old, changes: { "choice" => "manual:gold" }, note: NOTE) }
    Memberships::Account.write(@buyer, actor: @manager, action: :gift) do |a|
      a.gift!(code: "gold", reason: "核补资格", expected: a.revision, key: "upgrade")
    end
    assert_match(/会员资格/, assert_raises(Catalog::Error) { decide(old) }.message)
    assert_equal "gold", account.current["level"]
    current = estimate
    assert_equal "gold", current.basis.dig("level", "proposal", "target")
    assert_raises(Catalog::Error) { decide(current, changes: { "choice" => "manual:silver" }) }
    result = decide(current, changes: { "choice" => "manual:silver" }, note: NOTE)
    assert_equal "manual", result.dig("applied", "review")
    assert_equal %w[manual silver], account.current.values_at("source", "level")
    assert_equal NOTE, Request.note(@row, result, "review_note")
    refute_includes @row.reload.details.to_json, NOTE
    refute_includes Log.pluck(:details).to_json, NOTE
    refute_includes account.events.pluck(:details).to_json, NOTE
  end

  test "retaining an earned level explicitly keeps it after progress decreases" do
    publish_levels
    complete
    claim
    decide(estimate, changes: { "choice" => "keep" }, note: NOTE)
    assert_equal %w[manual silver], account.current.values_at("source", "level")
    assert_equal 0, account.progress["count"]
  end

  test "previously returned group may be used again without making the old order refundable" do
    publish_levels
    complete
    claim
    decide(estimate)
    assert_equal "basic", account.current["level"]
    first = @row
    @at += 6.hours
    complete(@card.reload, key: "evening")
    assert_equal 1, account.progress["count"]
    assert_raises(Catalog::Error) { Request.preview(@a, first.id) }
    assert_equal "confirmed", @entry.reload.state
    assert_equal 0, @card.reload.remaining["office"]
  end

  test "other open redemptions are projected once and actual remaining progress is rechecked" do
    publish_levels
    complete
    proof = Request.preview(@a, @row.id)["ticket"]
    claim
    first, number, old = @row, @number, estimate
    @at += 6.hours
    complete(pass_card, key: "second")
    assert_raises(Catalog::Error) { Request.request!(@a, @row.id, ticket: proof, reason: NOTE) }
    claim
    assert_raises(Catalog::Error) { decide(old) }
    quote = estimate
    assert_equal 2, account.progress["count"]
    assert_equal 0, quote.basis.dig("level", "proposal", "progress", "count")
    assert_equal 1, quote.basis.dig("level", "evidence", "reserved_uses")
    assert_equal "银卡", quote.basis.dig("level", "current_target")
    assert_equal "按合并建议 · 普通会员", quote.basis.dig("level", "options", "recommended")
    decide(quote)
    assert_equal 1, account.progress["count"]
    assert_equal "gold", account.current["level"]
    assert_equal "stale", @row.reload.details.dig("redemption", "level_review", "state")
    assert account.records.find_by!(number: "undo.#{@entry.id}").data["follow_up"]
    assert_equal "requested", first.reload.pass_returns.sole["status"]
    assert_raises(Catalog::Error) { Review.decide!(@desk, first.id, number: number, ticket: old.ticket) }
  end

  test "held refund, freeze, gift and lost authority stop stale reviews and cannot change the balance" do
    complete
    claim
    plan = estimate
    @card.reload.update!(gift_key: "pending", gift_until: 1.day.from_now)
    assert_raises(Catalog::Error) { decide(plan) }
    @card.update!(gift_key: nil, gift_until: nil)
    purchase = @card.pass_purchase
    PassPurchase.where(id: purchase.id).update_all(state: "retired")
    assert_raises(Catalog::Error) { estimate }
    PassPurchase.where(id: purchase.id).update_all(state: "paid")
    hold = @card.pass_entries.create!(kind: "refund", user: @buyer, number: "pending", bucket: "office", units: 1, cents: 12, state: "held")
    assert_raises(Catalog::Error) { estimate }
    hold.update!(state: "failed")
    assert_raises(Catalog::Error) { decide(plan) }
    plan = estimate
    @identity.update!(status: "disabled")
    assert_raises(Catalog::Error, Patients::Denied) { decide(plan) }
    @identity.update!(status: "active")
    other = create_authorized_admin!(username: "review_operator", role: "operator")
    assert_raises(Catalog::Error) { Review.decide!(other, @row.id, number: @number, ticket: plan.ticket) }
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { decide(plan) }
    assert_equal "confirmed", @entry.reload.state
  end

  test "an expired original remains expired without a new activation" do
    complete
    claim
    old = estimate
    expires = @card.reload.expires_at
    @card.update!(expires_at: Time.current)
    assert_raises(Catalog::Error) { decide(old) }
    quote = estimate
    assert quote.basis["expired"]
    decide(quote)
    assert_equal "expired", @card.reload.status
    assert_operator @card.expires_at, :<, expires
    assert Marketing::Passes.preview(card: @card, user: @buyer, bucket: "office", item: @service.code)
  end

  test "interruption returning immediately excludes the later application" do
    interrupt("return")
    assert_raises(Catalog::Error) { Request.preview(@a, @row.id) }
    assert_equal "returned", @entry.state
  end

  test "interruption retaining redemption is independently reviewable without changing settlement" do
    interrupt("keep")
    claim
    commission = @row.details["commission"]
    assert decide(estimate)["partial"]
    assert_equal commission, @row.reload.details["commission"]
    assert_equal "keep", @row.fulfillment.dig("termination", "pass")
  end

  test "membership off at completion cannot invent progress when enabled later" do
    policy = Memberships.policy
    Memberships.policy = nil
    complete
    claim
    Memberships.policy = policy
    refute estimate.basis.key?("level")
    assert_raises(Catalog::Error) { decide(estimate, changes: { "choice" => "keep" }, note: NOTE) }
    assert_no_difference "MembershipRecord.count" do
      decide(estimate)
    end
    assert_equal "returned", @entry.reload.state
  ensure
    Memberships.policy = policy
  end

  test "audit failure rolls back return and review, rejection changes neither ledger" do
    complete
    claim
    quote = estimate
    callback = ->(log) { raise "audit" if log.action == "appointment.pass_return_approved" }
    Log.set_callback(:create, :before, callback)
    assert_raises(RuntimeError) { decide(quote) }
    assert_equal 1, account.progress["count"]
    assert_equal "confirmed", @entry.reload.state
    assert_equal "requested", @row.reload.pass_returns.sole["status"]
    refute MarketingEvent.exists?(action: "return_use", pass_entry: @entry)
    reject = estimate("reject")
    assert_raises(Catalog::Error) { decide(reject, decision: "reject") }
    assert_raises(Catalog::Error) { decide(reject, note: NOTE) }
    decide(reject, decision: "reject", note: NOTE)
    assert_equal 1, account.progress["count"]
    assert_equal "rejected", @row.reload.pass_returns.sole["status"]
    assert_equal "confirmed", @entry.reload.state
    claim
    assert_equal 2, Request.history(@b, @row.id).size
  ensure
    Log.skip_callback(:create, :before, callback) if callback
  end

  test "order, card, membership and audit share scoped links and no cash refund" do
    publish_levels
    complete
    claim
    sign_in @desk
    list = { completion: "service_refund" }
    [ {}, { owner: @buyer.id }, { owner: @buyer.id, patient: @patient.id } ].each do |origin|
      get admins_orders_path(list.merge(origin))
      assert_response :success
      assert_select "tbody tr", text: /退次待审核/
      get admins_order_path(@row, origin.merge(pass_number: @number, pass_decision: "approve"))
      assert_response :success
      assert_select "#pass-review select[data-enhanced-select]", count: 1
      assert_select "#pass-review .modal-footer [data-admin-submit]", text: "核准退次"
      assert_select "#pass-returns > #return-#{@number}.card > .card-header .btn:not(.btn-sm)", count: 2
      assert_select "#pass-review", text: /按建议 · 普通会员/
      assert_select "#pass-review", text: /#{NOTE}/
      assert_select "#service-review, #benefit-review", count: 0
    end
    context = list.merge(owner: @buyer.id, patient: @patient.id, page: 2)
    submit = pass_return_admins_order_path(@row, context)
    changes = { number: @number, decision: "approve", ticket: css_select("#pass_return_ticket").first["value"], choice: "keep" }
    post submit, params: { pass_return: changes.merge(user_id: @other.id) }
    assert_response :bad_request
    post submit, params: { pass_return: changes }
    assert_response :unprocessable_content
    assert_select "#pass-review", text: /请填写原因/
    assert_equal "confirmed", @entry.reload.state
    changes.merge!(ticket: css_select("#pass_return_ticket").first["value"], review_note: NOTE)
    post submit, params: { pass_return: changes }
    assert_redirected_to admins_order_path(@row, context.merge(anchor: "pass-returns"))
    follow_redirect!
    assert_select "#pass-returns", text: /已退回一次/
    assert_select "#pass-returns", text: /已冲回 1 次/
    assert_equal %w[申请信息 审核处理 办理结果], css_select("#return-#{@number} [data-field-group]").map { _1["data-field-group"] }
    assert_select "#pass-returns form", count: 0
    post submit, params: { pass_return: changes }
    assert_response :unprocessable_content
    get admins_orders_path(list)
    assert_select "tbody tr", count: 0
    get admins_refund_records_path
    assert_response :forbidden
    get admins_benefit_path("plan", @card.pass_purchase_id)
    assert_response :success
    assert_select "#uses", text: /已退次/
    assert_select "#uses a[href*='pass-returns']"
    get admins_user_membership_path(@buyer)
    assert_response :success
    assert_select "#membership-transactions", text: /退次/
    assert_select "a[href*='pass-returns']", count: 2
    log = Log.find_by!(action: "appointment.pass_return_approved", target_id: @row.id)
    get admins_operation_log_path(log)
    assert_response :success
    assert_select "a[href*='pass-returns']"
    refute_includes response.body, NOTE
    assert_includes response.body, @number
  end

  test "retaining the current level remains applicable with another request pending" do
    publish_levels
    complete
    claim
    @at += 6.hours
    complete(pass_card, key: "another")
    claim
    result = decide(estimate, changes: { "choice" => "keep" }, note: NOTE)
    assert_equal 1, account.progress["count"]
    assert_equal "manual", account.current["source"]
    assert_equal "keep", result.dig("applied", "review")
    refute account.records.where("data->>'follow_up' = 'true'").exists?
  end

  test "independent paid upgrade invalidates pending choices and is never revoked by a visit return" do
    publish_levels
    complete
    claim
    old = estimate
    Memberships::Account.write(@buyer) do |a|
      a.confirm!(app: @apps.last, number: "independent", offer: a.quote("gold"))
      amount = a.prepare!(number: "independent")
      a.settle!(number: "independent", outcome: "paid", cents: amount)
    end
    assert_raises(Catalog::Error) { decide(old) }
    quote = estimate
    assert_equal [ "recommended" ], quote.basis.dig("level", "options").keys
    sign_in @desk
    get admins_order_path(@row, pass_number: @number, pass_decision: "approve")
    assert_select "#pass-review label[for='pass_return_choice']", text: "会员等级处理"
    assert_select ".user-select-none > #pass_return_choice.form-control.pe-none[disabled][value='保留为#{quote.basis.dig("level", "name")}']:not([name]):not([readonly])", count: 1
    assert_select "[id='pass_return_choice']", count: 1
    assert_select "#pass-review [name='pass_return[choice]']", count: 0
    assert_raises(Catalog::Error) { decide(quote, changes: { "choice" => "manual:basic" }, note: NOTE) }
    decide(quote)
    assert_equal %w[paid gold independent], account.current.values_at("source", "level", "purchase")
    assert_equal "active", account.records.find_by!(number: "independent").state
    assert_equal 0, account.progress["count"]
  end

  test "approval rechecks the original receipt and user scope, rejecting missing or mismatched evidence" do
    complete
    claim
    quote = estimate
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    original = grant.settings
    grant.update!(settings: original.merge("user_ids" => [ @other.id ]))
    assert_raises(Patients::Denied, ActiveRecord::RecordNotFound) { decide(quote) }
    grant.update!(settings: original)
    PassCard.where(id: @card.id).update_all(holder_id: @other.id)
    assert_raises(Catalog::Error) { decide(quote) }
    PassCard.where(id: @card.id).update_all(holder_id: @buyer.id)
    row = account.records.find_by!(number: "use.#{@entry.id}")
    row.update!(data: row.data.merge("appid" => @apps.last.appid))
    assert_raises(Catalog::Error) { estimate }
    row.update!(data: row.data.merge("appid" => @apps.first.appid))
    MarketingEvent.where(action: "use", pass_entry: @entry).delete_all
    assert_raises(Catalog::Error) { decide(quote) }
    assert_equal "requested", @row.reload.pass_returns.sole["status"]
    assert_equal "confirmed", @entry.reload.state
  end

  test "a separate open dispute and the original purchased group quantities survive" do
    source = pass_card.pass_purchase
    snapshot = source.snapshot.deep_dup
    snapshot["groups"]["other"] = snapshot["groups"]["office"].merge("units" => 3, "title" => "其他项目")
    purchase = PassPurchase.create!(user: @buyer, app: @apps.first, marketing_offer: source.marketing_offer,
      number: SecureRandom.hex, paid: 48000, paid_at: Time.current, state: "paid", snapshot: snapshot)
    card = PassCard.create!(pass_purchase: purchase, holder: @buyer, activate_by: @at + 2.days)
    complete(card)
    issue = [ { "status" => "open", "opened_at" => Time.current.iso8601 } ]
    @row.update!(details: @row.details.merge("complaints" => issue))
    claim
    assert_equal({ "office" => 0, "other" => 3 }, card.reload.remaining)
    decide(estimate)
    assert_equal({ "office" => 1, "other" => 3 }, card.reload.remaining)
    assert_equal snapshot, purchase.reload.snapshot
    assert_equal issue, @row.reload.details["complaints"]
  end

  private

  def interrupt(action)
    @row = booked(card: pass_card)
    begin_service
    travel 2.hours
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方核对提前结束") }
    Flow.handle!(@desk, @row.id, version: version, decision: "partial", checks: %w[parties service],
      note: NOTE, refund: "0", commission: "70", pass: action)
    @entry = PassEntry.find(@row.reload.fulfillment.fetch("pass_entry_id"))
  end

  def publish_levels
    @manager = create_authorized_admin!(username: "member_manager", role: "super_admin")
    levels = %w[silver gold].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[银卡 金卡][i], "enabled" => true, "rank" => i + 1,
        "auto" => true, "count" => i + 1, "amount" => (i + 1) * 5000, "plan" => "plan-#{code}", "price" => (i + 1) * 3900 }
    end
    Memberships::Rules.publish!(actor: @manager, version: Memberships::Rules.current.version,
      basis: "count", mode: "difference", levels: levels, reason: "调整")
  end

  def account = Memberships::Account.read(@buyer)
  def estimate(decision = "approve") = Review.preview(@desk, @row.id, number: @number, decision: decision)
  def decide(quote, **opts) = Review.decide!(@desk, @row.id, number: @number, ticket: quote.ticket, **opts)

  def complete(card = pass_card, key: "original")
    @card = card
    @row = booked(card: card, key: key)
    begin_service
    travel 4.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    Flow.confirm!(@b, @row.id, version: version)
    @entry = PassEntry.find(@row.reload.fulfillment.fetch("pass_entry_id"))
  end

  def claim
    proof = Request.preview(@a, @row.id).fetch("ticket")
    result = Request.request!(@b, @row.id, ticket: proof, reason: NOTE)
    assert_equal result, Request.request!(@a, @row.id, ticket: proof, reason: NOTE)
    @number = result.fetch("number")
  end
end
