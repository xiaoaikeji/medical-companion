require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class MiniProgramAppointmentCoversTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits

  TICKET = "appointment_cover_ticket"
  PLAIN = { choice: "none", use_points: false, coupon_id: nil, card_id: nil, bucket: nil }.freeze

  setup do
    prepare_appointments
    @mini_program = @apps.first
    @headers = auth
    @draft = { key: SecureRandom.hex(8), duplicate: nil, values: @values.merge(at: @at.utc.iso8601(3),
      contact: { name: "样本甲", phone: "00000" }, selected_skill_ids: [], requested_taker_id: nil, hospital_name: nil,
      address: nil, emergency_contact: nil, accept_coordination: false) }
  end

  test "explicit confirmation uses the exact intake ticket for the family pass, without redemption or activation" do
    card = pass_card
    @draft[:values].merge!(requested_taker_id: @taker.id, patient_id: @same.id, patient_version: @same.lock_version)
    @capture = true
    received = []
    trace = TracePoint.new(:call) do |event|
      if [ [ Appointments::Intake, :record! ], [ Appointments::Payment, :cover! ] ].include?([ event.defined_class, event.method_id ])
        received << event.binding.local_variable_get(:ticket)
      end
    end
    trace.enable do
      row = book(PLAIN.merge(choice: "card", card_id: card.id, bucket: "office"))
      sealed = row.details.fetch(TICKET)
      assert_equal 1, received.size
      assert_equal Appointments::Checkout.fingerprint(received.first), row.checkout["fingerprint"]
      assert_not_equal received.first, sealed
      assert_equal "held", card.pass_entries.sole.state
      assert_nil row.assignment["hold"]
      assert_nil card.reload.activated_at
      assert_equal @created, send_draft("appointments", @form)
      assert_equal sealed, row.reload.details[TICKET]
      assert_equal 1, Order.count
      assert_equal 0, Log.where(action: "appointment.covered").count
      get path("appointments/#{row.order_no}"), headers: @headers
      assert_response :ok
      refute_includes response.body, sealed
      refute_includes response.body, received.first
      before = row.lock_version
      result = confirm(row)
      assert_equal received.first, received.last
      assert_equal "held", row.assignment.dig("hold", "status")
      assert_equal "held", card.pass_entries.sole.state
      assert_nil card.reload.activated_at
      refute_includes result.to_json, sealed
      assert_equal "covered", send_draft("appointments", @form)["payment_status"]
      assert_nil row.reload.details[TICKET]
      reject_cover(row, body: { version: before })
      reject_cover(row)
      assert_equal "held", card.pass_entries.sole.state
      assert_equal 1, Log.where(action: "appointment.covered").count
      exported = [ row.snapshot, row.checkout, row.payment, row.refund, row.as_json, Log.pluck(:details),
        MarketingEvent.pluck(:facts, :result), @created, result ].to_json
      refute_includes exported, received.first
      refute_includes exported, sealed
    end
  end

  test "a fully covering coupon settles once with no staff or payment deadline" do
    coupon = voucher(@service.price)
    @capture = true
    row = book(PLAIN.merge(choice: "coupon", coupon_id: coupon.id))
    assert_equal "held", coupon.reload.state
    assert_empty MarketingEvent.where(action: "settle")
    confirm(row)
    assert_equal "dispatch", row.assignment["handoff"]
    assert_nil row.assignment["hold"]
    assert_equal "used", coupon.reload.state
    reject_cover(row)
    assert_equal({ "checkout" => 1, "coupon" => 1 }, MarketingEvent.where(action: "settle").group(:kind).count)
    assert_equal 1, Log.where(action: "appointment.covered").count
  end

  test "full points consumption waits for explicit confirmation and preserves the need to set a time" do
    @service.update!(rules: @service.rules.merge("points" => { "cap" => 100 }))
    @draft[:values].merge!(service_version: @service.lock_version, at: nil)
    grant_points(@service.price)
    @capture = true
    row = book(PLAIN.merge(use_points: true))
    assert_equal @service.price, Points::Book.read(@buyer).held
    confirm(row)
    assert_equal 0, Points::Book.read(@buyer).held
    assert_equal 1, PointOperation.where(kind: "spend").count
    assert_equal "time", row.assignment["handoff"]
    assert_nil row.scheduled_at
    reject_cover(row)
    assert_equal 1, PointOperation.where(kind: "spend").count
  end

  test "other buyers, another app of the buyer, revoked sessions and demo mode cannot spend a reservation" do
    old = ENV["STARTER_DEMO_MODE"]
    coupon = voucher(@service.price)
    row = book(PLAIN.merge(choice: "coupon", coupon_id: coupon.id))
    reject_cover(row, headers: {}, status: :unauthorized)
    reject_cover(row, headers: auth(@mini_program, @other), status: :not_found)
    reject_cover(row, app: @apps.last, status: :unauthorized)
    reject_cover(row, app: @apps.last, headers: auth(@apps.last), status: :not_found)
    ENV["STARTER_DEMO_MODE"] = "1"
    assert_equal "demo_submission_blocked", reject_cover(row, status: :unprocessable_content)["code"]
    ENV["STARTER_DEMO_MODE"] = old
    identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    identity.update!(status: "disabled")
    reject_cover(row, status: :forbidden)
    identity.update!(status: "active")
    reject_cover(row, status: :unauthorized)
    @headers = auth
    @mini_program.update!(status: "disabled")
    reject_cover(row, status: :forbidden)
    assert_equal "held", coupon.reload.state
    assert_empty Log.where(action: "appointment.covered")
  ensure
    ENV["STARTER_DEMO_MODE"] = old
  end

  test "only a current safe version is accepted without query, credential or payment override" do
    row = book(PLAIN.merge(choice: "coupon", coupon_id: voucher(@service.price).id))
    body = { version: row.lock_version }
    [ {}, [], [ body ], *[ -1, nil, 1.0, "1", 2**53, true, {}, [] ].map { |v| { version: v } } ].each do |invalid|
      reject_cover(row, body: invalid, status: :bad_request)
    end
    %i[amount_due paid status payment_status user_id appid order_id segment_number coupon_id card_id confirmation ticket].each do |key|
      reject_cover(row, body: body.merge(key => "ignored"), status: :bad_request)
    end
    assert_equal "[FILTERED]", request.filtered_parameters["ticket"]
    post path(route(row)), params: body, headers: @headers
    assert_response :bad_request
    post "#{path(route(row))}?version=1", params: body, as: :json, headers: @headers
    assert_response :bad_request
    post path(route(row)), params: body.to_json.sub("{", '{"version":0,'), headers: @headers.merge("CONTENT_TYPE" => "application/json")
    assert_response :bad_request
    reject_cover(row, body: { version: row.lock_version + 1 })
    reject_cover(row, body: { version: row.lock_version - 1 })
    assert_equal "pending_settlement", row.status
    assert_empty Log.where(action: "appointment.covered")
  end

  test "the original consent is never reconstructed for existing orders, cash or coordination" do
    selection = PLAIN.merge(choice: "coupon", coupon_id: voucher(@service.price).id)
    intake = Appointments::Intake.new(@a)
    input = { key: "historical", values: @values }
    ticket = intake.preview(**input, **selection).ticket
    legacy = intake.record!(**input, ticket: ticket)
    assert_equal "pending_settlement", legacy.status
    assert_nil legacy.details[TICKET]
    reject_cover(legacy)
    cash = book(PLAIN, draft: @draft.deep_merge(key: "paying", values: { at: nil }))
    assert_equal "pending_payment", cash.status
    reject_cover(cash)
    waiting = book(nil, draft: @draft.deep_merge(key: "waiting", values: { at: (@at + 11.hours).utc.iso8601(3), accept_coordination: true }))
    assert_equal "coordinating", waiting.status
    reject_cover(waiting)
    assert_empty Order.where.not(payment_no: nil)
    assert_empty Log.where(action: "appointment.covered")
  end

  test "retries never create a missing ticket or repair a damaged one and another order cannot supply it" do
    @draft[:values][:at] = nil
    row = book(PLAIN.merge(choice: "coupon", coupon_id: voucher(@service.price).id))
    original = row.details
    quote = row.checkout
    form = @form
    other = book(PLAIN.merge(choice: "coupon", coupon_id: voucher(@service.price).id), draft: @draft.merge(key: "another"))
    row.update_column(:details, original.except(TICKET))
    reject_cover(row)
    assert_equal "settling", send_draft("appointments", form)["payment_status"]
    assert_nil row.reload.details[TICKET]
    [ "damaged", nil, {}, other.details[TICKET], original[TICKET].reverse ].each do |value|
      row.update_column(:details, original.merge(TICKET => value))
      reject_cover(row)
    end
    row.update_column(:checkout, quote.merge("fingerprint" => other.checkout.fetch("fingerprint")))
    row.update_column(:details, original.merge(TICKET => other.details[TICKET]))
    reject_cover(row)
    row.update_column(:details, original)
    reject_cover(row)
    row.update_column(:checkout, quote)
    assert_empty Log.where(action: "appointment.covered")
    assert_equal 2, Coupon.where(state: "held").count
    confirm(row)
    assert_equal "pending_settlement", other.reload.status
  end

  test "cancelled orders cannot spend a released coupon even with a fresh version" do
    coupon = voucher(@service.price)
    row = book(PLAIN.merge(choice: "coupon", coupon_id: coupon.id))
    version = row.lock_version
    post path("appointments/#{row.order_no}/cancellation"), params: { version: version, reason: "time" }, headers: @headers, as: :json
    assert_response :ok
    assert_equal "cancelled", row.reload.status
    assert_equal "available", coupon.reload.state
    reject_cover(row, body: { version: version })
    reject_cover(row)
    assert_equal "closed", row.payment_status
    assert_empty Log.where(action: "appointment.covered")
    assert_equal "available", coupon.reload.state
  end

  test "loss of worker eligibility rolls back ticket consumption and holds the original card" do
    card = pass_card
    @draft[:values][:requested_taker_id] = @taker.id
    row = book(PLAIN.merge(choice: "card", card_id: card.id, bucket: "office"))
    @taker.update!(status: 4)
    reject_cover(row)
    assert_nil row.assignment["hold"]
    assert_equal "held", card.pass_entries.sole.state
    assert_nil card.reload.activated_at
    @taker.update!(status: 1)
    confirm(row)
    assert_equal "held", row.assignment.dig("hold", "status")
    assert_equal "held", card.pass_entries.sole.state
  end

  test "ticket persistence failure rolls back the order and reservation without a partial receipt" do
    coupon = voucher(@service.price)
    selection = PLAIN.merge(choice: "coupon", coupon_id: coupon.id)
    draft = @draft.merge(selection: selection)
    form = draft.merge(confirmation: send_draft("appointments/preview", draft)["confirmation"])
    callback = ->(record) { raise Catalog::Error if record.details[TICKET] }
    begin
      Order.set_callback(:update, :before, callback)
      assert_equal "appointment_unavailable", send_draft("appointments", form, status: :conflict)["code"]
    ensure
      Order.skip_callback(:update, :before, callback)
    end
    assert_empty Order.all
    assert_empty Log.where(action: "appointment.record")
    assert_empty MarketingEvent.where(action: "hold")
    assert_equal "available", coupon.reload.state
    row = book(selection)
    assert_equal "held", coupon.reload.state
    assert row.details[TICKET]
  end

  test "an audit failure or unexpected receipt rolls back the original ticket and every benefit mutation" do
    coupon = voucher(@service.price)
    row = book(PLAIN.merge(choice: "coupon", coupon_id: coupon.id))
    callback = ->(log) { raise Catalog::Error if log.action == "appointment.covered" }
    begin
      Log.set_callback(:create, :before, callback)
      reject_cover(row)
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    payment = Appointments::Payment
    original = payment.instance_method(:cover!)
    begin
      payment.define_method(:cover!) do |id, ticket:|
        original.bind_call(self, id, ticket: ticket)
        nil
      end
      reject_cover(row)
    ensure
      payment.define_method(:cover!, original)
    end
    assert_equal "held", coupon.reload.state
    assert_empty MarketingEvent.where(action: "settle")
    assert_empty Log.where(action: "appointment.covered")
    confirm(row)
    assert_equal "used", coupon.reload.state
    assert_equal 1, Log.where(action: "appointment.covered").count
  end

  test "a missing or mismatched original voucher hold cannot be replaced by a different benefit" do
    coupon = voucher(@service.price)
    row = book(PLAIN.merge(choice: "coupon", coupon_id: coupon.id))
    other = voucher(@service.price)
    coupon.update_column(:order_number, "mismatch")
    reject_cover(row, status: :not_found)
    assert_equal "available", other.reload.state
    assert_equal "pending_settlement", row.status
    assert row.details[TICKET].present?
    assert_empty MarketingEvent.where(action: "settle")
    coupon.update_column(:order_number, row.order_no)
    confirm(row)
    assert_equal "used", coupon.reload.state
    assert_equal "available", other.reload.state
  end

  private

  def auth(app = @mini_program, user = @buyer)
    identity = UserApp.for_app(app).find_by!(user: user)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(identity).fetch(:token)}" }
  end

  def path(action, app = @mini_program) = "/api/apps/wechat/#{app.appid}/#{action}"
  def route(row) = "appointments/#{row.order_no}/payment/cover"

  def send_draft(action, body, status: :ok)
    post path(action), params: body, as: :json, headers: @headers
    assert_response status
    refute_match(/ticket|fingerprint|identity_id|样本甲|SPECIMEN|phone|contact/, response.body)
    response.parsed_body
  end

  def book(selection, draft: @draft)
    choices = send_draft("appointments/options", draft)
    if selection
      assert (choices.fetch("cash") + choices.fetch("cards")).any? { |item| item["selection"] == selection.stringify_keys && item["quote"] }
    end
    body = draft.merge(selection: selection)
    preview = send_draft("appointments/preview", body)
    @form = body.merge(confirmation: preview.fetch("confirmation"))
    @created = send_draft("appointments", @form)
    row = Order.appointments.find_by!(order_no: @created["number"])
    assert_equal row.lock_version, @created["version"]
    if row.status == "pending_settlement"
      assert_equal [ 0, "settling", nil ], @created.values_at("amount_due", "payment_status", "expires_at")
      assert row.details[TICKET].present?
      assert_equal "unpaid", row.payment_status
      assert_nil row.payment_no
    else
      assert_nil row.details[TICKET]
    end
    row
  end

  def send_cover(row, body: { version: row.lock_version }, headers: @headers, app: @mini_program, status: :ok)
    post path(route(row), app), params: body, as: :json, headers: headers
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    return assert_empty(response.body) if status == :not_found

    refute_match(/ticket|fingerprint|identity_id|phone|patient|contact|payment_no|covered_at|coupon_id|card_id|SPECIMEN/, response.body)
    result = response.parsed_body
    if status == :conflict || status == :bad_request
      assert_equal %w[code message], result.keys.sort
      assert_equal status == :conflict ? "appointment_payment_unavailable" : "invalid_appointment_payment", result["code"]
    end
    result
  end

  def confirm(row)
    before = row.lock_version
    result = send_cover(row)
    row.reload
    assert_operator row.lock_version, :>, before
    assert_equal({ "number" => row.order_no, "segment_number" => nil, "version" => row.lock_version, "status" => "pending_confirmation",
      "payment_status" => "covered", "amount_due" => 0, "paid" => 0, "paid_at" => nil, "expires_at" => nil, "review" => false,
      "extension_review" => false }, result)
    assert_nil row.details[TICKET]
    assert_equal [ "covered", nil, nil, nil, 0 ], row.values_at(:payment_status, :paid_at, :expires_at, :payment_no, :paid)
    assert_equal [ "covered_at" ], row.payment.keys
    assert_empty Fund.all
    get path("appointments/#{row.order_no}"), headers: @headers
    assert_response :ok
    assert_equal result.except("segment_number", "paid_at", "expires_at", "review", "extension_review"),
      response.parsed_body.slice("number", "version", "status", "payment_status", "amount_due", "paid")
    result
  end

  def reject_cover(row, status: :conflict, **options)
    before = row.reload.attributes
    result = send_cover(row, status: status, **options)
    assert_equal before, row.reload.attributes
    result
  end
end
