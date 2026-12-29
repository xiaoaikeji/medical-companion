require "test_helper"
require_relative "../support/mini_program_staff_orders"
require_relative "../support/appointment_cash"
require_relative "../support/wechat_http_test"
require_relative "../support/wechat_pay_protocol"

class MiniProgramStaffOvertimesTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders
  include AppointmentCash
  include WechatHttpTest
  include WechatPayProtocol

  setup do
    install_wechat_stubs
    prepare_staff
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 30, unit_cents: 3000 }))
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "17:00" } ] } } })
    @mini_program = @apps.first
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @identity.update!(last_sign_in_at: Time.current)
    @pay = Appointments::Payment.new(@a)
    @transaction = "420000000000000000001"
  end

  teardown { remove_wechat_stubs }

  test "a worker confirms rounded original terms, the buyer alone purchases and the worker records the paid interval" do
    card = pass_card
    serving(card: card)
    original = @row.attributes.slice("payment", "checkout", "snapshot", "paid", "payment_no", "order_no")
    @service.update!(price: 500, rules: @service.rules.except("overtime"))
    @capture = true
    state = progress
    assert_equal [ version, nil, nil, false, nil, [] ], state.values_at("version", "from", "plan", "approved", "confirmation", "segments")
    quote = preview
    assert_equal [ 30, 30, 3000, 1, 3000 ], quote["plan"].values_at("minutes", "unit_minutes", "unit_cents", "units", "payable")
    assert_equal state["expected_end"], quote.dig("plan", "start_at")
    body = consent(quote)
    [ body.merge(minutes: 20), body.merge(payable: 1), body.merge(confirmation: "0" * 64) ].each do |wrong|
      extra("overtime/proposal", wrong, status: :conflict)
    end
    assert_equal body[:version], version
    proposal = extra("overtime/proposal", body)
    assert_equal "[FILTERED]", request.filtered_parameters["confirmation"]
    assert_equal [ "worker", false, quote["plan"] ], proposal.values_at("from", "approved", "plan")
    refute_equal quote["confirmation"], proposal["confirmation"]
    extra("overtime/proposal", body, status: :conflict)
    answer(proposal, "agree", status: :conflict)
    assert_empty segments
    assert_equal 1, Log.where(action: "appointment.extra_proposed").count
    current = buyer
    refute_equal proposal["confirmation"], current["confirmation"]
    buyer("response", consent(proposal).merge(decision: "agree"), status: :conflict)
    accepted = buyer("response", consent(current).merge(decision: "agree"))
    assert_equal true, progress["approved"]
    assert_empty segments
    staff_request("appointments/#{@row.order_no}/overtime/purchase", consent(accepted), status: :conflict)
    row = reserve(accepted)
    unpaid = progress
    assert_nil unpaid["plan"]
    assert_empty unpaid["segments"]
    assert_equal state["expected_end"], unpaid["expected_end"]
    act(row, "enter", status: :not_found)
    staff_request("appointments/#{@row.order_no}/supplements/#{row.order_no}/payment/checkout",
      { version: row.lock_version }, status: :conflict)
    assert_nil row.reload.payment_no
    assert_equal "unpaid", row.payment_status
    settle(row)
    paid = progress
    assert_equal quote.dig("plan", "end_at"), paid["expected_end"]
    assert_interval(paid, row, "scheduled")
    assert_nil paid["segments"].sole["started_at"]
    act(row, "enter", status: :conflict)
    travel_to row.scheduled_at
    old = revisions(row)
    act(row, "enter", old.merge(segment_version: old[:segment_version] - 1), status: :conflict)
    act(row, "enter", old.merge(version: old[:version] - 1), status: :conflict)
    extra("supplements/#{@row.order_no}/enter", old, status: :not_found)
    staff_request("#{assignment.sub(attempt, '111111111111')}/supplements/#{row.order_no}/enter", old, status: :not_found)
    switch(@token, "user")
    current_headers = switch(@token)
    act(row, "enter", old, status: :conflict)
    assert_empty row.reload.fulfillment
    @headers = current_headers
    entered = act(row, "enter")
    assert_interval(entered, row, "in_service")
    assert_equal Time.current.utc.iso8601(3), entered["segments"].sole["started_at"]
    act(row, "enter", old, status: :conflict)
    act(row, "finish", status: :conflict)
    travel 30.minutes
    finished = act(row, "finish")
    assert_interval(finished, row, "pending_completion")
    assert_equal Time.current.utc.iso8601(3), finished["segments"].sole["ended_at"]
    assert_equal false, finished["segments"].sole["partial"]
    act(row, "finish", status: :conflict)
    assert_equal 1, Log.where(action: "appointment.extra_entered").count
    assert_equal 1, Log.where(action: "appointment.extra_ended").count
    assert_equal "in_service", @row.reload.status
    assert_equal original, @row.attributes.slice(*original.keys)
    assert_equal 1, card.reload.pass_entries.size
    assert_equal "confirmed", card.pass_entries.sole.state
    assert_empty MarketingEvent.where(number: row.order_no)
    assert_nil row.reload.completed_at
  end

  test "buyer offers can be declined, agreed or withdrawn before purchase and signatures cannot be reused" do
    serving
    @capture = true
    buyer_offer
    state = progress
    assert_equal [ "buyer", false ], state.values_at("from", "approved")
    extra("overtime/response", consent(state).merge(decision: "agree", payable: 1), status: :conflict)
    closed = answer(state, "decline")
    assert_nil closed["plan"]
    buyer_offer
    current = progress
    answer(state, "agree", status: :conflict)
    extra("overtime/response", consent(state).merge(version: version, decision: "agree"), status: :conflict)
    agreed = answer(current, "agree")
    assert agreed["approved"]
    answer(agreed, "agree", status: :conflict)
    assert_equal true, buyer["approved"]
    assert_nil answer(agreed, "decline")["plan"]
    assert_empty segments
    assert_equal 1, Log.where(action: "appointment.extra_agreed").count
    assert_equal 2, Log.where(action: "appointment.extra_declined").count
  end

  test "a quote or offer digest is scoped to the issuing login, app and uninterrupted staff role" do
    serving
    proposal = consent(preview)
    device = switch(token_for(@binding))
    alternate = switch(token_for(UserApp.create!(user: @worker, app: @mini_program, openid: SecureRandom.hex)), app: @mini_program)
    extra("overtime/proposal", proposal, headers: device, status: :conflict)
    extra("overtime/proposal", proposal, headers: alternate, app: @mini_program, status: :conflict)
    switch(@token, "user")
    @headers = switch(@token)
    extra("overtime/proposal", proposal, status: :conflict)
    assert_nil @row.reload.details["overtime_offer"]
    buyer_offer
    state = progress
    answer(state, "agree", headers: device, status: :conflict)
    answer(state, "agree", headers: alternate, app: @mini_program, status: :conflict)
    assert_not progress["approved"]
    assert_empty segments
  end

  test "no permission is inferred from a business number, old login, old round or disabled personnel" do
    serving
    old = version
    foreign = UserApp.for_app(@mini_program).find_by!(user: @other)
    Taker.create!(area: @area, user: @other, name: "虚构", nickname: "示例", phone: "13900007777", status: 1)
    other = switch(token_for(foreign), app: @mini_program)
    [ [ "overtime", nil ], [ "overtime/preview", { version: old, minutes: 20 } ], [ "interrupt", interruption ] ].each do |path, form|
      extra(path, form, headers: other, app: @mini_program, status: :not_found)
      extra(path, form, headers: @buyer_headers, app: @mini_program, status: :conflict)
      extra(path, form, headers: {}, status: :unauthorized)
      extra(path, form, headers: headers_for(@token), status: :conflict)
      staff_request("#{assignment.sub(attempt, '111111111111')}/#{path}", form, status: :not_found)
    end
    @taker.update!(status: 4)
    assert_equal old, progress["version"]
    @taker.update!(status: 3)
    extra("overtime", status: :conflict)
    @taker.update!(status: 1)
    extra("interrupt", interruption, status: :conflict)
    @headers = switch(@token)
    MiniProgramSession.new(@program, @token).revoke!
    extra("overtime", status: :unauthorized)
    extra("interrupt", interruption, status: :unauthorized)
    assert_equal old, version
    assert_nil @row.fulfillment["ended_at"]
  end

  test "only exact JSON and server prices are accepted without hints, IDs, overrides or duplicate keys" do
    serving
    prior = version
    body = { version: prior, minutes: 20 }
    extra("overtime?version=1", status: :bad_request)
    [ nil, "20", 0, -1, 20.0, 2**31, true, [], {} ].each do |v|
      extra("overtime/preview", body.merge(minutes: v), status: :bad_request)
    end
    [ body.except(:version), body.merge(version: 2**53), body.merge(user_id: @worker.id),
      body.merge(price: 1), body.merge(segment_number: @row.order_no), body.merge(payable: 3000) ].each do |form|
      extra("overtime/preview", form, status: :bad_request)
    end
    post staff_path("#{assignment}/overtime/preview"), headers: @headers, params: body
    assert_response :bad_request
    post staff_path("#{assignment}/overtime/preview"), headers: @headers.merge("CONTENT_TYPE" => "application/json"),
      params: %({"version":#{prior},"minutes":1,"minutes":20})
    assert_response :bad_request
    proof = consent(preview)
    extra("overtime/proposal", proof.except(:confirmation), status: :bad_request)
    extra("overtime/proposal", proof.merge(confirmation: "A" * 64), status: :bad_request)
    extra("overtime/response", proof.merge(decision: "purchase"), status: :bad_request)
    extra("supplements/#{@row.order_no}/enter", { version: prior, segment_version: "3" }, status: :bad_request)
    extra("supplements/#{@row.order_no}/finish", { version: prior, segment_id: 1 }, status: :bad_request)
    [ nil, [], false, " ", "含\0字符" ].each { |v| extra("interrupt", interruption.merge(reason: v), status: :bad_request) }
    extra("interrupt", interruption.merge(ended_at: "now"), status: :bad_request)
    extra("interrupt", interruption.merge(reason: "虚构隐私" * 100), status: :conflict)
    extra("interrupt", interruption.merge(reason: "000 00-00"), status: :conflict)
    assert_equal prior, version
    assert_empty segments
  end

  test "proposal-only conflicts do not change the order but a conflict on the original must survive the failed request" do
    serving
    prior = version
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "11:05" } ] } } })
    extra("overtime/preview", { version: prior, minutes: 30 }, status: :conflict)
    assert_equal prior, version
    assert_nil @row.details["overtime_problem"]
    @taker.update!(audit: { blocked_service_ids: [ @service.id ] })
    result = extra("overtime/preview", { version: prior, minutes: 30 }, status: :conflict)
    assert_equal "overtime_review", result["code"]
    assert @row.reload.details["overtime_problem"]
    assert_operator version, :>, prior
    assert_equal 1, Log.where(action: "appointment.extra_problem").count
    assert_empty segments
  end

  test "bad signatures or bindings stop an offer and paid segment terms are immutable" do
    serving
    buyer_offer
    details = @row.reload.details.deep_dup
    invalid = details.deep_dup
    invalid["overtime_offer"]["buyer"]["id"] = @other.id
    @row.update!(details: invalid)
    extra("overtime", status: :conflict)
    invalid = details.deep_dup
    invalid["overtime_offer"]["plan"]["binding"] = "0" * 64
    @row.update!(details: invalid)
    extra("overtime", status: :conflict)
    @row.update!(details: details)
    answer(progress, "agree")
    row = reserve(buyer)
    settle(row)
    travel_to row.scheduled_at
    changed = row.checkout.deep_dup
    changed["agreement"]["plan"]["binding"] = "0" * 64
    assert_raises(ActiveRecord::RecordInvalid) { row.update!(checkout: changed) }
    assert_interval(progress, row.reload, "scheduled")
    assert_empty row.reload.fulfillment
  end

  test "a received payment sent to review is never exposed as time available to enter" do
    serving
    before = progress["expected_end"]
    buyer_offer
    answer(progress, "agree")
    row = reserve(buyer)
    start(row)
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday.to_s => [ { start: "09:00", end: "11:05" } ] } } })
    notify(row, data(row))
    assert_response :success
    assert_equal "paid", row.reload.payment_status
    assert_equal "review", row.details["extension_state"]
    current = progress
    assert_empty current["segments"]
    assert_equal before, current["expected_end"]
    travel_to row.scheduled_at
    act(row, "enter", status: :not_found)
    assert_empty row.reload.fulfillment
  end

  test "two segments are ordered, a partial first interval keeps the next one blocked" do
    serving
    first = paid_interval
    second = paid_interval(setup: false)
    assert_equal [ first.order_no, second.order_no ], progress["segments"].pluck("segment_number")
    travel_to first.scheduled_at
    act(second, "enter", status: :conflict)
    act(first, "enter")
    travel 10.minutes
    result = act(first, "finish")
    assert_equal true, result["segments"].first["partial"]
    travel_to second.scheduled_at
    act(second, "enter", status: :conflict)
    assert_equal "scheduled", second.reload.status
    assert_empty second.fulfillment
    assert_empty first.reload.overtime_refunds
    assert_empty second.overtime_refunds
  end

  test "interruption closes the active interval, blocks completion and immediately withdraws access without a refund" do
    serving
    row = paid_interval
    @capture = true
    travel_to row.scheduled_at
    progress
    act(row, "enter")
    travel 11.minutes
    form = interruption
    extra("interrupt", form.merge(version: form[:version] - 1), status: :conflict)
    result = extra("interrupt", form)
    assert_equal "[FILTERED]", request.filtered_parameters["reason"]
    assert_equal %w[attempt_no number state status version], result.keys.sort
    assert_equal [ @row.order_no, attempt, version, "pending_completion", "interrupted" ],
      result.values_at("number", "attempt_no", "version", "status", "state")
    assert_equal @worker.id, @row.fulfillment.dig("termination", "actor_id")
    assert_equal form[:reason], @row.fulfillment.dig("termination", "reason")
    assert_equal @row.fulfillment["ended_at"], row.reload.fulfillment["ended_at"]
    assert row.details["partial"]
    assert_nil @row.fulfillment["completion_due_at"]
    assert_nil @row.fulfillment["completion_submitted_at"]
    assert_includes @row.fulfillment["completion_blocks"], "interruption"
    assert_includes @row.fulfillment["completion_blocks"], "extra"
    assert_equal "pending_completion", row.status
    assert_equal 1, Log.where(action: "appointment.interrupted").count
    refute_includes Log.where(target_id: @row.id).pluck(:details).to_json, form[:reason]
    staff_request(assignment, status: :not_found)
    extra("overtime", status: :not_found)
    extra("interrupt", form, status: :conflict)
    act(row, "finish", status: :not_found)
    assert_equal :blocked, Appointments::Completion.confirm!(@a, @row.id, version: version)
    assert_nil @row.reload.completed_at
    assert_empty row.overtime_refunds
    assert_empty Fund.all
  end

  test "audit failure rolls back interruption, its segment and its timing" do
    serving
    row = paid_interval
    travel_to row.scheduled_at
    act(row, "enter")
    travel 2.minutes
    original = [ @row.reload.attributes, row.reload.attributes ]
    callback = ->(event) { raise Catalog::Error, "虚构隐私" if event.action == "appointment.interrupted" }
    begin
      Log.set_callback(:create, :before, callback)
      extra("interrupt", interruption, status: :conflict)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_equal original, [ @row.reload.attributes, row.reload.attributes ]
    assert_empty Log.where(action: "appointment.extra_ended")
    assert_empty Log.where(action: "appointment.interrupted")
    assert_interval(progress, row, "in_service")
  end

  test "interruption withdraws an agreed offer before payment without starting a completion clock" do
    serving
    buyer_offer
    answer(progress, "agree")
    agreed = buyer
    result = extra("interrupt", interruption)
    assert_equal "interrupted", result["state"]
    buyer("purchase", consent(agreed), status: :conflict)
    assert_nil @row.reload.details["overtime_offer"]
    assert_empty segments
    assert_nil @row.fulfillment["completion_due_at"]
    assert_nil @row.fulfillment["completion_submitted_at"]
    assert_equal [ "interruption" ], @row.fulfillment["completion_blocks"]
    assert_empty Log.where(action: "appointment.extra_reserved")
  end

  test "an unstarted or completed service has no worker overtime and cannot be interrupted" do
    staff_booking
    accept_staff_order
    extra("overtime", status: :not_found)
    extra("interrupt", interruption, status: :conflict)
    begin_work
    buyer_offer
    travel 61.minutes
    extra("completion", { version: version, feedback: nil })
    assert_nil @row.reload.details["overtime_offer"]
    extra("overtime", status: :not_found)
    extra("interrupt", interruption, status: :conflict)
    assert_empty Log.where(action: "appointment.interrupted")
    assert_equal "submitted", @row.reload.fulfillment["state"]
  end

  private

  def serving(card: nil)
    staff_booking(card: card)
    accept_staff_order
    begin_work
  end

  def begin_work
    travel_to @at + 1.minute
    extra("arrival", { version: version, note: "样本到场", location: nil, missing: %w[location photo],
      reason: "定位失败并禁拍", place: "示例服务台" })
    Appointments::Fulfillment.handle!(@desk, @row.id, version: version, operation: "approve", checks: %w[arrival],
      note: "虚构到场核实", arrived_at: Time.zone.iso8601(@row.fulfillment["submitted_at"]))
    code = Appointments::Fulfillment.code(@a, @row.id, version: version, arrived: true)
    extra("start", { version: version, code: code })
    assert_equal "in_service", @row.reload.status
  end

  def extra(path, body = nil, **options)
    result = staff_request("#{assignment}/#{path}", body, **options)
    refute_match(/booking|binding|fingerprint|手机号|contact|address|transaction|payment|offer_key|worker_id|actor_id|termination|reason|commission|样本服务中断/, response.body)
    result
  end

  def progress = extra("overtime")
  def preview = extra("overtime/preview", { version: version, minutes: 20 })
  def interruption = { version: version, reason: "样本服务中断" }
  def segments = Order.for_parents(@row.id).order(:id).to_a
  def revisions(row) = { version: version, segment_version: row.reload.lock_version }

  def act(row, step, body = revisions(row), **options)
    extra("supplements/#{row.order_no}/#{step}", body, **options)
  end

  def assert_interval(state, row, status)
    item = state.fetch("segments").sole
    assert_equal %w[segment_number segment_version status minutes start_at end_at started_at ended_at partial].sort, item.keys.sort
    assert_equal [ row.order_no, row.reload.lock_version, status, 30 ], item.values_at("segment_number", "segment_version", "status", "minutes")
    assert_equal row.status, status
    assert_equal version, state["version"]
  end

  def consent(quote)
    { version: quote["version"], confirmation: quote["confirmation"], minutes: quote.dig("plan", "minutes"), payable: quote.dig("plan", "payable") }
  end

  def answer(state, decision, **options)
    extra("overtime/response", consent(state).merge(decision: decision), **options)
  end

  def buyer(step = nil, body = nil, status: :ok)
    path = [ "appointments", @row.order_no, "overtime", step ].compact.join("/")
    staff_request(path, body, headers: @buyer_headers, app: @mini_program, status: status)
  end

  def buyer_offer
    quote = buyer("preview", { version: version, minutes: 20 })
    buyer("proposal", consent(quote))
  end

  def reserve(quote)
    result = buyer("purchase", consent(quote))
    Order.for_parents(@row.id).find_by!(order_no: result["segment_number"])
  end

  def settle(row, setup: true)
    start(row, setup: setup)
    @transaction = @transaction.next
    notify(row, data(row))
    assert_response :success
    assert_equal "paid", row.reload.payment_status
    row
  end

  def paid_interval(setup: true)
    buyer_offer
    answer(progress, "agree")
    settle(reserve(buyer), setup: setup)
  end
end
