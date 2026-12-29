require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class MiniProgramAppointmentIntakesTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include AppointmentSetup
  include AppointmentBenefits

  OPTIONS = "appointments/options"
  PREVIEW = "appointments/preview"
  CREATE = "appointments"
  NONE = { choice: "none", use_points: false, coupon_id: nil, card_id: nil, bucket: nil }.freeze
  PRICES = %w[activated available_points card_name coupon_name discount_cents expires_at group offset_cents
    payable_cents payment_minutes points price_cents remaining units].freeze

  setup do
    prepare_appointments
    @draft = { key: "booking_#{@buyer.id}", duplicate: nil, values: @values.merge(at: @at.utc.iso8601(3),
      contact: { name: "样本甲", phone: "00000" }, selected_skill_ids: [], requested_taker_id: nil, hospital_name: nil,
      address: nil, emergency_contact: nil, accept_coordination: false) }
  end

  test "only the verified buyer can compare and reserve the coupon, points and named worker once" do
    @capture = true
    grant_points(3000)
    coupon = voucher
    @draft[:values][:requested_taker_id] = @taker.id
    choices = choices_for(@draft)
    best = choices["cash"].first
    assert_equal [ 18800, 2000, 1680, 3000, 1680, 15120, 15 ],
      best["quote"].values_at("price_cents", "discount_cents", "points", "available_points", "offset_cents", "payable_cents", "payment_minutes")
    assert_equal coupon.id, best["selection"]["coupon_id"]
    form = quote_for(@draft, best["selection"], best["quote"])
    assert_equal 0, Points::Book.read(@buyer).held
    assert_equal "available", coupon.reload.status
    assert_empty Order.all
    reject_intake(CREATE, form, app: @apps.last)
    assert_empty Order.all

    logs = []
    capture = ->(event) { logs << event.payload[:params] }
    result = ActiveSupport::Notifications.subscribed(capture, "start_processing.action_controller") { create_order(form) }
    [ logs.sole, request.filtered_parameters ].each do |params|
      assert_equal [ "[FILTERED]" ] * 5, params.values_at("key", "values", "duplicate", "selection", "confirmation")
    end
    @capture = false
    row = Order.sole
    assert_equal [ "pending_payment", "unpaid", 15120 ], result.values_at("status", "payment_status", "amount_due")
    assert_equal @apps.first.id, row.app_id
    assert_equal "held", row.assignment.dig("hold", "status")
    assert_equal @taker.id, row.assignment["requested_taker_id"]
    assert_nil row.taker_id
    assert_equal "held", coupon.reload.status
    assert_equal row.order_no, coupon.order_number
    assert_equal 1680, Points::Book.read(@buyer).held
    assert_equal row.id, PointOperation.where(kind: "hold").sole.order_id
    assert_equal @draft[:values][:contact].stringify_keys, row.details["contact"]
    refute_equal @draft[:values][:contact][:phone], @patient.reload.phone
    assert_nil @buyer.reload.verified_mobile
    assert_in_delta 15.minutes, row.expires_at - Time.current, 2
    @settings.update!(settings: @settings.settings.merge("payment_minutes" => 20))
    travel 16.minutes
    assert_equal result, send_intake(CREATE, form, app: @apps.last)
    assert_equal result, send_intake(CREATE, form)
    assert_equal 1, Order.count
    assert_equal 1, Log.where(action: "appointment.record").count
    assert_equal 1, PointOperation.where(kind: "hold").count
    assert_equal @apps.first.id, row.reload.app_id
    reject_intake(CREATE, form.merge(selection: NONE))
    reject_intake(CREATE, form.deep_merge(values: { contact: { name: "样本乙" } }))
    reject_intake(OPTIONS, @draft)
    assert_detail(result)
    refute_match(/样本甲|SPECIMEN|TEST-ONLY/, [ row.checkout, MarketingEvent.pluck(:facts, :result), Log.pluck(:details) ].to_s)
  end

  test "the buyer chooses a single reduction or voucher, an incompatible points option stays unavailable" do
    admin = create_authorized_admin!(username: "pricing", role: "operator")
    level = { "code" => "silver", "name" => "银卡", "rank" => 1, "enabled" => true, "auto" => true, "count" => 3,
      "minimum" => 18000, "discount" => 1000, "services" => [ @service.code ], "overrides" => {} }
    Memberships::Rules.publish!(actor: admin, version: 0, basis: "count", mode: "difference", reason: "开通", levels: [ level ])
    Memberships::Account.write(@buyer, actor: admin, action: :gift) do |account|
      account.gift!(code: "silver", reason: "回访", expected: account.revision, key: "gift")
    end
    grant_points(3000)
    coupon = voucher(stack: false)
    @capture = true
    cash = choices_for(@draft)["cash"]
    disabled = cash.find { |item| item.dig("selection", "coupon_id") == coupon.id && item.dig("selection", "use_points") }
    assert_nil disabled["quote"]
    assert disabled["error"].present?
    reject_intake(PREVIEW, @draft.merge(selection: disabled["selection"]))
    member = cash.find { |item| item.dig("selection", "choice") == "member" && item.dig("selection", "use_points") }
    form = quote_for(@draft, member["selection"], member["quote"])
    assert_equal 16020, create_order(form)["amount_due"]
    assert_equal "available", coupon.reload.status
    assert_equal %w[member points], Order.sole.checkout["discounts"].pluck("kind")
  end

  test "the holder can book for family with one card unit but no redemption, staff hold or payment" do
    card = pass_card
    pass_card(holder: @other)
    @capture = true
    @draft[:values].merge!(patient_id: @same.id, patient_version: @same.lock_version, requested_taker_id: @taker.id)
    offer = choices_for(@draft)["cards"].sole
    assert_equal card.id, offer.dig("selection", "card_id")
    assert_equal [ "门诊关怀卡", "门诊陪同", 1, 1, false, 0 ],
      offer["quote"].values_at("card_name", "group", "remaining", "units", "activated", "payable_cents")
    form = quote_for(@draft, offer["selection"], offer["quote"])
    assert_empty card.pass_entries
    result = create_order(form)
    assert_equal [ "pending_settlement", "settling", 0, nil ], result.values_at("status", "payment_status", "amount_due", "expires_at")
    assert_nil card.reload.activated_at
    assert_equal "held", card.pass_entries.sole.state
    row = Order.sole
    assert_equal @same.id, row.patient_id
    assert_nil row.assignment["hold"]
    assert_detail(result)
    @capture = false
    assert_equal result, send_intake(CREATE, form)
    assert_equal 1, card.pass_entries.count
  end

  test "coordination requires affirmative consent and cannot silently convert into a priced order" do
    @taker.update!(status: 4)
    coupon = voucher
    grant_points(500)
    reject_intake(OPTIONS, @draft, code: "coordination_available")
    @capture = true
    @draft[:values][:accept_coordination] = true
    assert_equal({ "coordinating" => true, "cash" => [], "cards" => [] }, choices_for(@draft))
    form = quote_for(@draft, nil, nil)
    reject_intake(CREATE, form.deep_merge(values: { contact: { phone: "11111" } }))
    reject_intake(CREATE, form, app: @apps.last)
    @taker.update!(status: 1)
    reject_intake(CREATE, form)
    @taker.update!(status: 4)
    result = create_order(form)
    assert_equal [ "coordinating", "unpaid", nil, nil ], result.values_at("status", "payment_status", "amount_due", "expires_at")
    assert_nil Order.sole.checkout
    assert_equal "available", coupon.reload.status
    assert_equal 0, Points::Book.read(@buyer).held
    assert_detail(result)
    @capture = false
    assert_equal result, send_intake(CREATE, form, app: @apps.last)
  end

  test "hard overlaps cannot be bypassed, advisory duplicates bind the other order and a fresh request key" do
    @capture = true
    choices_for(@draft)
    initial = create_order(quote_for(@draft))
    other = @draft.merge(key: "overlap")
    reject_intake(OPTIONS, other)
    @service.update!(rules: @service.rules.merge("requires_presence" => false))
    other[:values][:service_version] = @service.lock_version
    warning = send_intake(OPTIONS, other, status: :conflict)
    assert_equal %w[code duplicate_confirmation duplicates message], warning.keys.sort
    assert_equal "duplicate_appointment", warning["code"]
    assert_equal [ initial.slice("number", "version") ], warning["duplicates"]
    assert_match(/\A[0-9a-f]{64}\z/, warning["duplicate_confirmation"])
    another = other.merge(key: "book_again", duplicate: { key: other[:key], confirmation: warning["duplicate_confirmation"] })
    reject_intake(OPTIONS, another.merge(key: other[:key]), status: :bad_request)
    reject_intake(OPTIONS, another, app: @apps.last)
    reject_intake(OPTIONS, another.deep_merge(duplicate: { confirmation: "e" * 64 }))
    choices_for(another)
    form = quote_for(another)
    second = create_order(form)
    refute_equal initial["number"], second["number"]
    @capture = false
    assert_equal second, send_intake(CREATE, form, app: @apps.last)
    reject_intake(OPTIONS, another.merge(key: "third"))
    assert_equal 2, Order.count
  end

  test "manual campus and pending time do not authorize card use and full coverage never starts a payment" do
    pass_card
    voucher(18800)
    @capture = true
    @draft[:values].merge!(hospital_id: nil, hospital_name: "虚构样本院区", at: nil)
    options = choices_for(@draft)
    assert_nil options["cards"].sole["quote"]
    assert options["cards"].sole["error"].present?
    reject_intake(PREVIEW, @draft.merge(selection: options["cards"].sole["selection"]))
    free = options["cash"].first
    form = quote_for(@draft, free["selection"], free["quote"])
    result = create_order(form)
    assert_equal [ "pending_settlement", 0, nil, nil ], result.values_at("status", "amount_due", "expires_at", "scheduled_at")
    assert_equal "虚构样本院区", Order.sole.details["hospital_name"]
    assert_empty PassEntry.all
    assert_detail(result)
  end

  test "home visits require an address and a time, emergency contacts are accepted only when required" do
    emergency = { name: "样本乙", phone: "11111" }
    reject_intake(OPTIONS, @draft.deep_merge(values: { emergency_contact: emergency }), status: :bad_request)
    @service.update!(location_type: "home", rules: @service.rules.merge("emergency_contact_required" => true))
    @draft[:values].merge!(service_version: @service.lock_version, hospital_id: nil, address: "虚构样本地址")
    reject_intake(OPTIONS, @draft, status: :unprocessable_content, code: "emergency_contact_required")
    @draft[:values][:emergency_contact] = emergency
    reject_intake(OPTIONS, @draft.deep_merge(values: { at: nil }))
    reject_intake(OPTIONS, @draft.deep_merge(values: { address: nil, hospital_id: @hospital.id }))
    @capture = true
    choices_for(@draft)
    form = quote_for(@draft)
    reject_intake(CREATE, form.deep_merge(values: { address: "更改地点" }))
    create_order(form)
    assert_equal emergency.stringify_keys, Order.sole.details["emergency_contact"]
    assert_equal "虚构样本地址", Order.sole.details["address"]
    assert_empty @patient.reload.profile
  end

  test "mobile verification is checked again on submission, and a missing rule never silently disables it" do
    form = quote_for(@draft)
    @settings.update!(settings: @settings.settings.except("verify_mobile"))
    reject_intake(CREATE, form)
    @settings.update!(settings: @settings.settings.merge("verify_mobile" => true))
    [ [ OPTIONS, @draft ], [ PREVIEW, form.except(:confirmation) ], [ CREATE, form ] ].each do |action, input|
      reject_intake(action, input, status: :unprocessable_content, code: "mobile_verification_required")
    end
    assert_empty Order.all
    @buyer.verify_mobile!("1" + "0" * 10)
    create_order(quote_for(@draft))
    refute_equal @buyer.reload.verified_mobile, Order.sole.details.dig("contact", "phone")
  end

  test "wrong patients, foreign benefits, revoked sessions and disabled applications cannot order" do
    coupon = voucher
    card = pass_card(holder: @other)
    form = quote_for(@draft)
    foreign = @draft.deep_merge(values: { patient_id: @foreign.id, patient_version: @foreign.lock_version })
    reject_intake(PREVIEW, @draft.merge(selection: NONE.merge(choice: "card", card_id: card.id, bucket: "office")))
    reject_intake(PREVIEW, foreign.merge(selection: NONE.merge(choice: "coupon", coupon_id: coupon.id)), user: @other)
    reject_intake(CREATE, foreign.merge(selection: NONE, confirmation: form[:confirmation]), user: @other)
    assert_empty send_intake(OPTIONS, foreign, user: @other)["cash"].filter_map { |item| item["selection"]["coupon_id"] }
    headers = auth
    [ [ OPTIONS, @draft ], [ PREVIEW, form.except(:confirmation) ], [ CREATE, form ] ].each do |action, input|
      post path(action), params: input, as: :json
      assert_response :unauthorized
      post path(action, @apps.last), headers: headers, params: input, as: :json
      assert_response :unauthorized
      reject_intake(action, input, user: @other, status: :not_found)
    end
    UserApp.for_app(@apps.first).find_by!(user: @buyer).update!(sessions: {})
    post path(CREATE), params: form, headers: headers, as: :json
    assert_response :unauthorized
    @apps.last.update!(status: "disabled")
    post path(CREATE, @apps.last), params: form, headers: auth(@apps.last), as: :json
    assert_response :forbidden
    assert_empty Order.all
  end

  test "only the current project, patient, staff account, price and selection can be confirmed" do
    @draft[:values][:requested_taker_id] = @taker.id
    coupon = voucher
    form = quote_for(@draft)
    reject_intake(CREATE, form.merge(key: "changed"))
    reject_intake(CREATE, form.merge(confirmation: "f" * 64))
    reject_intake(CREATE, form.merge(selection: NONE.merge(choice: "coupon", coupon_id: coupon.id)))
    reject_intake(CREATE, form.deep_merge(values: { patient_id: @same.id }))
    reject_intake(CREATE, form.deep_merge(values: { requested_taker_id: nil }))
    @taker.update!(user: @other)
    reject_intake(CREATE, form)
    @taker.update!(user: @worker)
    @settings.update!(settings: @settings.settings.merge("payment_minutes" => 35))
    reject_intake(CREATE, form)
    @service.update!(price: 20000)
    reject_intake(CREATE, form)
    reject_intake(CREATE, form.deep_merge(values: { service_version: @service.lock_version }))
    @draft[:values][:service_version] = @service.lock_version
    newer = quote_for(@draft)
    @patient.update!(name: "新样本")
    reject_intake(CREATE, newer)
    reject_intake(CREATE, newer.deep_merge(values: { patient_version: @patient.lock_version }))
    @patient.update!(deleted_at: Time.current)
    reject_intake(OPTIONS, @draft, status: :not_found)
    assert_empty Order.all
  end

  test "sale closure preserves eligible existing card bookings while a change of holder invalidates the quote" do
    card = pass_card
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    @draft[:values][:service_version] = @service.lock_version
    available = choices_for(@draft)
    assert_empty available["cash"]
    reject_intake(PREVIEW, @draft.merge(selection: NONE))
    form = quote_for(@draft, available["cards"].sole["selection"])
    card.update!(holder: @other)
    reject_intake(CREATE, form)
    assert_empty card.pass_entries
    assert_empty Order.all
  end

  test "only strict JSON with exact fields, safe IDs, minute timestamps and compatible choices is accepted" do
    form = quote_for(@draft)
    [ { service_id: 1.0 }, { patient_id: "1" }, { service_version: -1 }, { patient_version: 2**53 }, { area_id: 0 },
      { selected_skill_ids: [ nil ] }, { selected_skill_ids: [ 1, 1 ] }, { requested_taker_id: false }, { accept_coordination: "false" },
      { at: "2027-02-30T08:00:00.000Z" }, { at: @at.to_s }, { at: (@at + 1.second).utc.iso8601(3) },
      { hospital_name: "另一院区" }, { contact: nil }, { contact: { name: "" } }, { contact: { phone: [] } },
      { contact: { id_number: "hidden" } }, { emergency_contact: {} }, { materials: {} }, { patient: {} },
      { source: {} }, { amount_cents: 0 }, { user_id: @buyer.id } ].each do |bad|
      reject_intake(OPTIONS, @draft.deep_merge(values: bad), status: :bad_request)
    end
    [ { key: "" }, { key: "x" * 65 }, { key: "a b" }, { duplicate: true }, { duplicate: { key: "a" } },
      { selection: NONE }, { ticket: "raw" }, { app_id: @apps.first.id } ].each do |bad|
      reject_intake(OPTIONS, @draft.merge(bad), status: :bad_request)
    end
    [ { use_points: 1 }, { choice: "other" }, { choice: "coupon" }, { card_id: 1 },
      { choice: "card", card_id: 1, bucket: "office", use_points: true }, { coupon_id: 1, choice: "member" },
      { coupon_id: 2**53, choice: "coupon" }, { amount: 1 } ].each do |bad|
      reject_intake(PREVIEW, @draft.merge(selection: NONE.merge(bad)), status: :bad_request)
    end
    [ form.except(:key), form.except(:confirmation), form.except(:selection), form.except(:duplicate),
      form.merge(confirmation: "Z" * 64), form.merge(confirmation: []), form.merge(ticket: "raw") ].each do |input|
      reject_intake(CREATE, input, status: :bad_request)
    end
    [ [ OPTIONS, @draft ], [ PREVIEW, form.except(:confirmation) ], [ CREATE, form ] ].each do |action, input|
      post path(action), headers: auth, params: input
      assert_response :bad_request
      post "#{path(action)}?area_id=1", headers: auth, params: input, as: :json
      assert_response :bad_request
      raw = input.to_json.sub('"values":{', '"values":{"patient_id":1,')
      post path(action), headers: auth.merge("CONTENT_TYPE" => "application/json"), params: raw
      assert_response :bad_request
    end
    reject_intake(OPTIONS, @draft.deep_merge(values: { contact: { name: @patient.id_number } }))
    reject_intake(OPTIONS, @draft.deep_merge(values: { contact: { name: "0" * 18 } }))
    assert_empty Order.all
  end

  test "demo mode blocks all three submissions" do
    old = ENV["STARTER_DEMO_MODE"]
    form = quote_for(@draft)
    ENV["STARTER_DEMO_MODE"] = "1"
    [ [ OPTIONS, @draft ], [ PREVIEW, form.except(:confirmation) ], [ CREATE, form ] ].each do |action, input|
      reject_intake(action, input, status: :unprocessable_content, code: "demo_submission_blocked")
    end
    assert_empty Order.all
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "failed audit and a mismatched stored booking roll back the new order and every benefit hold" do
    coupon = voucher
    grant_points(3000)
    form = quote_for(@draft, NONE.merge(choice: "coupon", coupon_id: coupon.id, use_points: true))
    callback = ->(event) { raise Catalog::Error if event.action == "appointment.record" }
    begin
      Log.set_callback(:create, :before, callback)
      reject_intake(CREATE, form)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    flow = Appointments::Intake
    original = flow.instance_method(:record!)
    begin
      flow.define_method(:record!) do |**args|
        row = original.bind_call(self, **args)
        row.update_column(:checkout, row.checkout.merge("fingerprint" => "changed"))
        row
      end
      reject_intake(CREATE, form)
    ensure
      flow.define_method(:record!, original)
    end
    assert_equal "available", coupon.reload.status
    assert_equal 0, Points::Book.read(@buyer).held
    assert_empty Order.all
    create_order(form)
  end

  private

  def auth(app = @apps.first, user = @buyer)
    @headers ||= {}
    @headers[[ app.id, user.id ]] ||= begin
      identity = UserApp.for_app(app).find_by!(user: user)
      { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
    end
  end

  def path(action, app = @apps.first) = "/api/apps/wechat/#{app.appid}/#{action}"

  def send_intake(action, body, app: @apps.first, status: :ok, user: @buyer)
    post path(action, app), params: body, headers: auth(app, user), as: :json
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    return if status == :not_found && response.body.empty?
    refute_match(/样本甲|样本乙|SPECIMEN|TEST-ONLY|ticket|identity_id|commission|worker_user|allocations|fingerprint|patient_id|"contact"|虚构样本地址|虚构样本院区/, response.body)
    response.parsed_body
  end

  def choices_for(draft)
    auth
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      result = send_intake(OPTIONS, draft)
      assert_equal %w[cards cash coordinating], result.keys.sort
      (result["cash"] + result["cards"]).each do |option|
        assert_equal %w[error quote selection], option.keys.sort
        assert_equal NONE.keys.map(&:to_s).sort, option["selection"].keys.sort
        if option["error"]
          assert_nil option["quote"]
        else
          assert_equal PRICES, option["quote"].keys.sort
        end
      end
      result
    end
  end

  def quote_for(draft, selection = NONE, expected = :any)
    auth
    body = draft.merge(selection: selection)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      result = send_intake(PREVIEW, body)
      assert_equal %w[confirmation coordinating quote selection], result.keys.sort
      assert_equal selection&.stringify_keys, result["selection"] if selection
      assert_equal selection.nil?, result["coordinating"]
      if selection
        assert_equal PRICES, result["quote"].keys.sort
        assert_equal expected, result["quote"] unless expected == :any
      else
        assert_nil result["selection"]
        assert_nil result["quote"]
      end
      assert_match(/\A[0-9a-f]{64}\z/, result["confirmation"])
      body.merge(confirmation: result["confirmation"])
    end
  end

  def create_order(form)
    result = nil
    assert_no_difference([ "Fund.count", "MembershipRecord.count" ]) do
      assert_difference([ "Order.count", 'Log.where(action: "appointment.record").count' ]) do
        result = send_intake(CREATE, form)
      end
    end
    assert_equal %w[amount_due expires_at number payment_status scheduled_at status version], result.keys.sort
    row = Order.find_by!(order_no: result["number"])
    assert_equal [ @buyer.id, @apps.first.id, form[:key], form[:values][:patient_id], row.lock_version ],
      [ row.user_id, row.app_id, row.idempotency_key, row.patient_id, result["version"] ]
    assert_equal [ "unpaid", 0, nil, 0 ], row.values_at(:payment_status, :paid, :payment_no, :refunded)
    result
  end

  def assert_detail(result)
    get path("appointments/#{result.fetch('number')}"), headers: auth
    assert_response :ok
    assert_equal result.except("expires_at"), response.parsed_body.slice(*result.except("expires_at").keys)
  end

  def reject_intake(action, body, status: :conflict, app: @apps.first, code: nil, user: @buyer)
    auth(app, user)
    assert_no_difference([ "Order.count", "Log.count", "PointOperation.count", "PassEntry.count", "MarketingEvent.count" ]) do
      result = send_intake(action, body, app: app, status: status, user: user)
      if status == :not_found
        assert_empty response.body
      else
        assert_equal %w[code message], result.keys.sort
        assert_equal code || (status == :bad_request ? "invalid_appointment_input" : "appointment_unavailable"), result["code"]
      end
    end
  end
end
