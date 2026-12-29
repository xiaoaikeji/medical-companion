require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class MiniProgramAppointmentCoordinatedCheckoutsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentBenefits

  Flow = Appointments::Coordination
  OPTIONS = "coordination/checkout/options"
  PREVIEW = "coordination/checkout/preview"
  CONFIRM = "coordination/checkout/confirm"
  COVER = "payment/cover"
  TICKET = "appointment_cover_ticket"
  NONE = { choice: "none", use_points: false, coupon_id: nil, card_id: nil, bucket: nil }.freeze
  PRICES = %w[activated available_points card_name coupon_name discount_cents expires_at group offset_cents
    payable_cents payment_minutes points price_cents remaining units].freeze

  setup do
    prepare_appointments
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 45, "payment_minutes" => 12))
    @desk = create_authorized_admin!(username: "coordinated_desk", role: "customer_service")
    @entry = @apps.last
    @headers = auth(@entry)
    @origin = auth(@apps.first)
    @row = record(@a, "unpriced", at: @at + 4.hours, accept_coordination: true)
  end

  test "the agreed original keeps its source and price while current discounts and the slot are held exactly once" do
    agree!
    snapshot = @row.snapshot
    source = @row.source
    @service.update!(price: 22200)
    coupon = voucher
    grant_points(3000)
    @capture = true
    option = choices["cash"].first
    assert_equal [ 18800, 2000, 1680, 3000, 1680, 15120, 12 ],
      option["quote"].values_at("price_cents", "discount_cents", "points", "available_points", "offset_cents", "payable_cents", "payment_minutes")
    form = preview(option["selection"], expected: option["quote"])
    assert Flow.open?(@row.reload)
    assert_nil @row.checkout
    assert_nil @row.expires_at
    assert_nil @row.amount_due
    assert_equal @at + 4.hours, @row.scheduled_at
    assert_equal "available", coupon.reload.state
    assert_equal 0, Points::Book.read(@buyer).held
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    logs = []
    capture = ->(event) { logs << event.payload[:params] }
    result = ActiveSupport::Notifications.subscribed(capture, "start_processing.action_controller") { confirm(form) }
    [ logs.sole, request.filtered_parameters ].each do |params|
      assert_equal [ "[FILTERED]", "[FILTERED]" ], params.values_at("selection", "confirmation")
    end
    assert_equal [ "pending_payment", "unpaid", 15120 ], result.values_at("status", "payment_status", "amount_due")
    assert_equal [ snapshot, source, @at ], [ @row.snapshot, @row.source, @row.scheduled_at ]
    assert_in_delta 12.minutes, @row.expires_at - Time.current, 2
    assert_equal @row.expires_at.utc.iso8601(3), result["expires_at"]
    assert_equal "held", @row.assignment.dig("hold", "status")
    assert_equal @taker.id, @row.coordination["taker_id"]
    assert_equal @service.lock_version, @row.checkout["service_version"]
    assert_nil @row.details[TICKET]
    assert_equal "held", coupon.reload.state
    assert_equal @row.order_no, coupon.order_number
    assert_equal 1680, Points::Book.read(@buyer).held
    assert_equal @row.id, PointOperation.where(kind: "hold").sole.order_id
    reject_action(CONFIRM, form)
    reject_action(CONFIRM, form.merge(version: version))
    reject_action(COVER, { version: version })
    assert_equal 1, Log.where(action: "appointment.checkout").count
    assert_equal 1, MarketingEvent.where(kind: "checkout", action: "confirm").count
  end

  test "a full coupon crosses apps only after a fresh quote and explicit settlement in the confirming app" do
    agree!
    coupon = voucher(18800)
    selection = NONE.merge(choice: "coupon", coupon_id: coupon.id)
    from_origin = preview(selection, app: @apps.first, headers: @origin)
    reject_action(CONFIRM, from_origin)
    assert_equal "available", coupon.reload.state
    @capture = true
    option = choices["cash"].first
    form = preview(selection, expected: option.fetch("quote"))
    refute_equal from_origin[:confirmation], form[:confirmation]
    received = []
    trace = TracePoint.new(:call) do |event|
      if [ [ Appointments::CoordinatedCheckout, :confirm! ], [ Appointments::Payment, :cover! ] ].include?([ event.defined_class, event.method_id ])
        received << event.binding.local_variable_get(:ticket)
      end
    end
    trace.enable do
      result = confirm(form)
      assert_pending(result)
      sealed = @row.details.fetch(TICKET)
      original = received.sole
      refute_equal original, sealed
      assert_equal Appointments::Checkout.fingerprint(original), @row.checkout["fingerprint"]
      assert_equal "held", coupon.reload.state
      get path("", app: @apps.first).delete_suffix("/"), headers: @origin
      assert_response :ok
      refute_includes response.body, original
      refute_includes response.body, sealed
      reject_action(COVER, { version: version }, :not_found, app: @apps.first, headers: @origin)
      reject_action(COVER, { version: form[:version] })
      reject_action(CONFIRM, form)
      assert_equal 1, received.size
      assert_equal "held", coupon.reload.state
      covered = cover
      assert_equal [ original, original ], received
      assert_equal "used", coupon.reload.state
      reject_action(COVER, { version: result["version"] })
      reject_action(COVER, { version: version })
      exported = [ @row.as_json, @row.checkout, @row.snapshot, @row.payment, Log.pluck(:details),
        MarketingEvent.pluck(:facts, :result), result, covered ].to_json
      refute_includes exported, original
      refute_includes exported, sealed
    end
    assert_equal 1, Log.where(action: "appointment.covered").count
  end

  test "the original card unit stays held without activation or redemption through explicit cover" do
    agree!
    card = pass_card
    @entry, @headers = @apps.first, @origin
    @capture = true
    option = choices["cards"].sole
    assert_equal [ "card", card.id, "office" ], option["selection"].values_at("choice", "card_id", "bucket")
    form = preview(option["selection"], expected: option["quote"])
    assert_empty card.pass_entries
    assert_pending(confirm(form))
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    @taker.update!(status: 4)
    reject_action(COVER, { version: version })
    assert @row.details[TICKET]
    @taker.update!(status: 1)
    cover
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
  end

  test "full points stay on hold until cover and cannot be spent twice" do
    agree!
    @service.update!(rules: @service.rules.merge("points" => { "cap" => 100 }))
    grant_points(18800)
    @capture = true
    option = choices["cash"].first
    assert_pending(confirm(preview(option["selection"], expected: option["quote"])))
    assert_equal 18800, Points::Book.read(@buyer).held
    assert_empty PointOperation.where(kind: "spend")
    cover
    reject_action(COVER, { version: version })
    assert_equal 0, Points::Book.read(@buyer).held
    assert_equal 1, PointOperation.where(kind: "spend").count
  end

  test "disabled combinations remain unavailable while the buyer can confirm the plain price" do
    agree!
    coupon = voucher(stack: false)
    grant_points(2000)
    @capture = true
    cash = choices["cash"]
    item = cash.find { |o| o.dig("selection", "coupon_id") == coupon.id && o.dig("selection", "use_points") }
    assert_nil item["quote"]
    assert_equal "本次不能同时使用该券和积分", item["error"]
    reject_action(PREVIEW, { version: version, selection: item["selection"] })
    plain = cash.find { |o| o["selection"] == NONE.stringify_keys }
    result = confirm(preview(NONE, expected: plain["quote"]))
    assert_equal 18800, result["amount_due"]
    assert_equal "available", coupon.reload.state
    assert_equal 0, Points::Book.read(@buyer).held
  end

  test "only an agreed original can be priced and a reselected or cancelled proposal invalidates the old quote" do
    reject_action(OPTIONS, { version: version })
    propose!
    reject_action(PREVIEW, { version: version, selection: NONE })
    offer = submit_action("coordination/receipt", { version: version })
    reject_action(OPTIONS, { version: version })
    submit_action("coordination/response", { version: offer["version"], decision: "agree", confirmed_duplicates: [] })
    form = preview
    submit_action("coordination/response", { version: version, decision: "reselect" })
    reject_action(CONFIRM, form)
    reject_action(PREVIEW, { version: version, selection: NONE })
    agree!
    reject_action(CONFIRM, form.merge(version: version))
    renewed = preview
    Flow.respond!(@a, @row.id, version: version, decision: :cancel, reason: "time")
    reject_action(CONFIRM, renewed)
    reject_action(OPTIONS, { version: version })
    assert_equal "cancelled", @row.status
    assert_nil @row.checkout
  end

  test "a changed account, patient, service, worker or payment deadline cannot reuse an earlier quote" do
    agree!
    form = preview
    @patient.update!(name: "样本新名")
    reject_action(CONFIRM, form)
    form = preview
    @service.update!(price: 19800)
    reject_action(CONFIRM, form)
    form = preview
    @settings.update!(settings: @settings.settings.merge("payment_minutes" => 10))
    reject_action(CONFIRM, form)
    form = preview
    @taker.update!(status: 4)
    reject_action(CONFIRM, form)
    reject_action(OPTIONS, { version: version })
    @taker.update!(status: 1)
    @worker.update!(status: "disabled")
    reject_action(CONFIRM, form)
    assert Flow.open?(@row)
    assert_empty MarketingEvent.where(kind: "checkout")
  end

  test "mobile verification is checked on all three actions and a missing rule remains closed" do
    agree!
    form = preview
    @settings.update!(settings: @settings.settings.merge("verify_mobile" => true))
    [ [ OPTIONS, form.slice(:version) ], [ PREVIEW, form.except(:confirmation) ], [ CONFIRM, form ] ].each do |action, body|
      result = reject_action(action, body, :unprocessable_content)
      assert_equal "mobile_verification_required", result["code"]
    end
    @settings.update!(settings: @settings.settings.except("verify_mobile"))
    reject_action(CONFIRM, form)
    assert Flow.open?(@row)
  end

  test "another order, a different reduction and a fresh version cannot supply confirmation" do
    agree!
    grant_points(1500)
    coupon = voucher
    form = preview
    reject_action(CONFIRM, form.merge(selection: NONE.merge(choice: "coupon", coupon_id: coupon.id)))
    reject_action(CONFIRM, form.merge(selection: NONE.merge(use_points: true)))
    reject_action(CONFIRM, form.merge(confirmation: "0" * 64))
    first = @row
    @row = record(@a, "sibling", at: @at + 7.hours, accept_coordination: true, patient_id: @same.id, patient_version: @same.lock_version)
    agree!
    assert_equal form[:version], version
    reject_action(CONFIRM, form)
    assert Flow.open?(first.reload)
    assert Flow.open?(@row)
    assert_equal "available", coupon.reload.state
    assert_equal 0, Points::Book.read(@buyer).held
  end

  test "the original selection is never replaced after a voucher, points balance or card changes" do
    agree!
    coupon = voucher
    grant_points(2000)
    card = pass_card
    points = preview(NONE.merge(use_points: true))
    grant_points(500)
    reject_action(CONFIRM, points)
    discounted = preview(NONE.merge(choice: "coupon", coupon_id: coupon.id))
    coupon.update!(state: "used")
    reject_action(CONFIRM, discounted)
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    assert_empty choices["cash"]
    reject_action(PREVIEW, { version: version, selection: NONE })
    redemption = preview(NONE.merge(choice: "card", card_id: card.id, bucket: "office"))
    card.update!(holder: @other)
    reject_action(CONFIRM, redemption)
    assert_empty card.pass_entries
    assert_nil @row.checkout
  end

  test "a newly overlapping service invalidates the agreed duplicate list" do
    @service.update!(rules: @service.rules.merge("requires_presence" => false))
    @values[:service_version] = @service.lock_version
    @row = record(@a, "delegate", at: @at + 7.hours, accept_coordination: true)
    agree!
    form = preview
    record(@a, "overlap")
    reject_action(CONFIRM, form)
    reject_action(OPTIONS, { version: version })
    assert Flow.open?(@row)
    assert_nil @row.checkout
  end

  test "an unrelated buyer, invalid entry, withdrawn session, missing patient or demo cannot act" do
    old = ENV["STARTER_DEMO_MODE"]
    agree!
    form = preview
    other = auth(@apps.first, @other)
    [ [ OPTIONS, form.slice(:version) ], [ PREVIEW, form.except(:confirmation) ], [ CONFIRM, form ] ].each do |action, body|
      reject_action(action, body, :unauthorized, headers: {})
      reject_action(action, body, :unauthorized, app: @apps.first)
      reject_action(action, body, :not_found, app: @apps.first, headers: other)
      reject_action(action, body, :not_found, number: "bad")
      ENV["STARTER_DEMO_MODE"] = "1"
      assert_equal "demo_submission_blocked", reject_action(action, body, :unprocessable_content)["code"]
      ENV["STARTER_DEMO_MODE"] = old
    end
    binding = UserApp.for_app(@entry).find_by!(user: @buyer)
    binding.update!(status: "disabled")
    reject_action(CONFIRM, form, :forbidden)
    binding.update!(status: "active")
    reject_action(CONFIRM, form, :unauthorized)
    @headers = auth(@entry)
    @patient.update_column(:deleted_at, Time.current)
    reject_action(CONFIRM, form, :not_found)
    @entry.update!(status: "disabled")
    reject_action(CONFIRM, form, :forbidden)
    assert_nil @row.checkout
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "only JSON with exact field sets and safe integer versions can reach checkout" do
    agree!
    form = preview
    [ [ OPTIONS, form.slice(:version) ], [ PREVIEW, form.except(:confirmation) ], [ CONFIRM, form ] ].each do |action, body|
      [ {}, [], [ body ], *[ nil, false, "1", 1.5, -1, 2**53 ].map { |v| body.merge(version: v) } ].each do |invalid|
        reject_action(action, invalid, :bad_request)
      end
      %i[app_id user_id amount_due patient_id taker_id ticket segment_number].each do |field|
        reject_action(action, body.merge(field => "虚构隐私"), :bad_request)
      end
      post path(action), headers: @headers, params: body
      assert_response :bad_request
      post "#{path(action)}?v=0", headers: @headers, params: body, as: :json
      assert_response :bad_request
      post path(action), headers: @headers.merge("CONTENT_TYPE" => "application/json"), params: body.to_json.sub("{", '{"version":0,')
      assert_response :bad_request
      reject_action(action, body.merge(version: version - 1))
      reject_action(action, body.merge(version: version + 1))
    end
    reject_action(OPTIONS, form.except(:confirmation), :bad_request)
    reject_action(PREVIEW, form, :bad_request)
    reject_action(CONFIRM, form.except(:confirmation), :bad_request)
    [ [], "A" * 64, nil, "0" * 63, "a" * 65 ].each { |value| reject_action(CONFIRM, form.merge(confirmation: value), :bad_request) }
    assert_nil @row.checkout
  end

  test "the complete compatible selection is mandatory, duplicate JSON keys and raw credentials are rejected" do
    agree!
    form = preview
    bad = [ nil, [], {}, NONE.except(:bucket), NONE.merge(choice: "points"), NONE.merge(use_points: 1), NONE.merge(card_id: 1),
      NONE.merge(choice: "coupon", coupon_id: 2**53), NONE.merge(choice: "coupon", coupon_id: "1"),
      NONE.merge(choice: "coupon", coupon_id: 1.5), NONE.merge(choice: "member", coupon_id: 1), NONE.merge(amount: 1),
      NONE.merge(choice: "card", card_id: 1, bucket: " "), NONE.merge(choice: "card", card_id: 1, bucket: "office", use_points: true) ]
    bad.each { |value| reject_action(PREVIEW, form.except(:confirmation).merge(selection: value), :bad_request) }
    reject_action(CONFIRM, form.merge(selection: nil), :bad_request)
    post path(CONFIRM), headers: @headers.merge("CONTENT_TYPE" => "application/json"),
      params: form.to_json.sub('"choice":', '"choice":"member","choice":')
    assert_response :bad_request
    reject_action(CONFIRM, form.merge(ticket: "虚构隐私", selection: { bucket: "虚构隐私" }), :bad_request)
    assert_equal [ "[FILTERED]" ] * 3, request.filtered_parameters.values_at("selection", "confirmation", "ticket")
    assert_nil @row.checkout
  end

  test "audit failure and an unexpected service return both roll back the confirmed quote, coupon and point holds" do
    agree!
    coupon = voucher
    grant_points(2000)
    form = preview(NONE.merge(choice: "coupon", coupon_id: coupon.id, use_points: true))
    callback = ->(log) { raise Catalog::Error, "虚构隐私" if log.action == "appointment.checkout" }
    begin
      Log.set_callback(:create, :before, callback)
      reject_action(CONFIRM, form)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    flow = Appointments::CoordinatedCheckout
    original = flow.instance_method(:confirm!)
    begin
      flow.define_method(:confirm!) do |*arguments, **keywords|
        original.bind_call(self, *arguments, **keywords)
        nil
      end
      reject_action(CONFIRM, form)
    ensure
      flow.define_method(:confirm!, original)
    end
    assert_equal "available", coupon.reload.state
    assert_equal 0, Points::Book.read(@buyer).held
    assert Flow.open?(@row)
    confirm(form)
    assert_equal "held", coupon.reload.state
  end

  test "failed ticket storage rolls back pricing and the only card unit" do
    agree!
    card = pass_card
    form = preview(NONE.merge(choice: "card", card_id: card.id, bucket: "office"))
    callback = ->(record) { raise Catalog::Error, "虚构隐私" if record.details[TICKET] }
    begin
      Order.set_callback(:update, :before, callback)
      reject_action(CONFIRM, form)
    ensure
      Order.skip_callback(:update, :before, callback)
    end
    assert_empty card.pass_entries
    assert_nil @row.checkout
    assert Flow.open?(@row)
    assert_pending(confirm(form))
    assert_equal "held", card.pass_entries.sole.state
  end

  test "a missing or altered coordinated ticket, withdrawal of access and cancellation prevent settlement" do
    agree!
    coupon = voucher(18800)
    form = preview(NONE.merge(choice: "coupon", coupon_id: coupon.id))
    assert_pending(confirm(form))
    data = @row.details
    @row.update_column(:details, data.except(TICKET))
    reject_action(COVER, { version: version })
    reject_action(CONFIRM, form)
    assert_nil @row.details[TICKET]
    @row.update_column(:details, data.merge(TICKET => "damaged"))
    reject_action(COVER, { version: version })
    @row.update_column(:details, data.deep_merge("assignment" => { "coordination" => { "confirmed_at" => 2.hours.ago.iso8601(6) } }))
    reject_action(COVER, { version: version }, :not_found)
    @row.update_column(:details, data)
    UserApp.for_app(@entry).find_by!(user: @buyer).update!(sessions: {})
    reject_action(COVER, { version: version }, :unauthorized)
    @headers = auth(@entry)
    assert_equal "held", coupon.reload.state
    submit_action("cancellation", { version: version, reason: "time" })
    reject_action(COVER, { version: version })
    assert_equal "cancelled", @row.status
    assert_equal "available", coupon.reload.state
    assert_empty Log.where(action: "appointment.covered")
  end

  private

  def auth(app, buyer = @buyer)
    identity = UserApp.for_app(app).find_by!(user: buyer)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def version = @row.reload.lock_version

  def propose!
    ticket = Flow.options(@desk, @row.id, version: version, at: @at).sole.ticket
    @row = Flow.propose!(@desk, @row.id, version: version, ticket: ticket)
  end

  def agree!
    propose!
    offer = submit_action("coordination/receipt", { version: version })
    reply = submit_action("coordination/response", { version: offer["version"], decision: "agree", confirmed_duplicates: offer.fetch("duplicates") })
    assert_equal [ "agreed", version ], reply.values_at("state", "version")
    assert Flow.open?(@row)
  end

  def path(action, app: @entry, number: @row.order_no)
    "/api/apps/wechat/#{app.appid}/appointments/#{number}/#{action}"
  end

  def submit_action(action, body, app: @entry, headers: @headers, number: @row.order_no, status: :ok)
    post path(action, app: app, number: number), headers: headers, params: body, as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    return if status == :not_found && response.body.empty?

    refute_match(/SPECIMEN|TEST-ONLY|虚构隐私|ticket|identity_id|commission|worker_user|allocations|fingerprint|patient_id|contact|payment_no|openid/, response.body)
    response.parsed_body
  end

  def reject_action(action, body, status = :conflict, **options)
    original = @row.reload.attributes
    counts = [ Order.count, MarketingEvent.count, PointOperation.count, PassEntry.count, Log.count ]
    result = submit_action(action, body, status: status, **options)
    assert_equal original, @row.reload.attributes
    assert_equal counts, [ Order.count, MarketingEvent.count, PointOperation.count, PassEntry.count, Log.count ]
    if status == :not_found
      assert_empty response.body
    elsif [ :bad_request, :conflict ].include?(status) && action != COVER
      assert_equal %w[code message], result.keys.sort
      assert_equal status == :conflict ? "coordination_checkout_unavailable" : "invalid_coordination_checkout", result["code"]
    end
    result
  end

  def choices
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      result = submit_action(OPTIONS, { version: version })
      assert_equal %w[cards cash number version], result.keys.sort
      assert_equal [ @row.order_no, version ], result.values_at("number", "version")
      (result["cash"] + result["cards"]).each do |item|
        assert_equal %w[error quote selection], item.keys.sort
        assert_equal NONE.stringify_keys.keys.sort, item["selection"].keys.sort
        if item["error"]
          assert_nil item["quote"]
        else
          assert_equal PRICES, item["quote"].keys.sort
        end
      end
      result
    end
  end

  def preview(selection = NONE, expected: nil, **options)
    body = { version: version, selection: selection }
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      result = submit_action(PREVIEW, body, **options)
      assert_equal %w[confirmation number quote selection version], result.keys.sort
      assert_equal [ @row.order_no, version, selection.stringify_keys ], result.values_at("number", "version", "selection")
      assert_equal PRICES, result["quote"].keys.sort
      assert_equal expected, result["quote"] if expected
      assert_match(/\A[0-9a-f]{64}\z/, result["confirmation"])
      body.merge(confirmation: result["confirmation"])
    end
  end

  def confirm(form)
    result = nil
    assert_no_difference([ "Fund.count", "Order.count", "MembershipRecord.count" ]) do
      assert_difference('Log.where(action: "appointment.checkout").count') do
        result = submit_action(CONFIRM, form)
      end
    end
    assert_equal %w[amount_due expires_at number payment_status scheduled_at status version], result.keys.sort
    assert_equal [ @row.order_no, version, @at.utc.iso8601(3) ], result.values_at("number", "version", "scheduled_at")
    assert_operator result["version"], :>, form[:version]
    assert_equal [ @buyer.id, @apps.first.id, "checkout" ], [ @row.user_id, @row.app_id, @row.coordination["state"] ]
    assert_equal [ "unpaid", 0, nil, nil, nil ], @row.values_at(:payment_status, :paid, :paid_at, :payment_no, :taker_id)
    result
  end

  def assert_pending(result)
    assert_equal [ "pending_settlement", "settling", 0, nil ], result.values_at("status", "payment_status", "amount_due", "expires_at")
    assert_nil @row.assignment["hold"]
    assert @row.details.fetch(TICKET).present?
    assert_empty MarketingEvent.where(action: "settle")
    assert_empty Log.where(action: "appointment.covered")
  end

  def cover
    result = submit_action(COVER, { version: version })
    assert_equal %w[amount_due expires_at extension_review number paid paid_at payment_status review segment_number status version], result.keys.sort
    assert_equal [ @row.order_no, nil, version, "pending_confirmation", "covered", 0, 0, nil, nil, false, false ],
      result.values_at("number", "segment_number", "version", "status", "payment_status", "amount_due", "paid", "paid_at", "expires_at", "review", "extension_review")
    assert_equal "held", @row.assignment.dig("hold", "status")
    assert_equal "notify", @row.assignment["handoff"]
    assert_nil @row.details[TICKET]
    assert_nil @row.payment_no
    result
  end
end
