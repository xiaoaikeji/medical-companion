require "test_helper"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class AppointmentCheckoutTest < ActiveSupport::TestCase
  include AppointmentSetup
  include AppointmentBenefits

  setup do
    prepare_appointments
    @intake = Appointments::Intake.new(@a)
    @input = { key: "first", values: @values }
  end

  test "quote is read-only, coupon and point lots are held once, retry and clock never extend the deadline" do
    grant_points(3000)
    coupon = voucher
    before = [ Order.count, PointOperation.count, MarketingEvent.count, Log.count ]
    quote = @intake.preview(**@input, choice: "coupon", coupon_id: coupon.id, use_points: true)
    assert_equal [ 18800, 2000, 1680, 1680, 15120 ], quote.terms.values_at("price", "discount", "points", "offset", "payable")
    assert_equal before, [ Order.count, PointOperation.count, MarketingEvent.count, Log.count ]
    assert_equal "available", coupon.reload.status
    assert_raises(Appointments::Intake::Invalid) { @intake.record!(**@input) }
    assert_raises(Appointments::Pricing::Changed) { @intake.record!(**@input, ticket: quote.ticket + "x") }
    row = Appointments::Intake.new(@b).record!(**@input, ticket: quote.ticket)
    assert_equal @apps.last, row.app
    assert_equal "held", coupon.reload.status
    assert_equal row.order_no, coupon.order_number
    assert_equal 1680, Points::Book.read(@buyer).held
    assert_equal row.id, PointOperation.find_by!(kind: "hold").order_id
    assert_equal 15120, row.amount_due
    assert row.payment_open?
    assert_in_delta 15.minutes, row.expires_at - Time.current, 2
    deadline = row.expires_at
    @settings.update!(settings: @settings.settings.merge("payment_minutes" => 25))
    travel_to(deadline + 1.minute) do
      assert_equal deadline, @intake.record!(**@input, ticket: quote.ticket).expires_at
      refute row.reload.payment_open?
      assert_equal 1680, Points::Book.read(@buyer).held
      assert_raises(Marketing::Pending) { Marketing::Checkout.settle!(user: @buyer, number: row.order_no, outcome: "unknown", cents: 0) }
      assert_equal "held", coupon.reload.status
    end
    assert_not row.update(expires_at: 2.days.from_now)
    assert_not row.reload.update(checkout: {})
    assert_equal 1, MarketingEvent.where(kind: "checkout", number: row.order_no).count
    refute_match(/130000|TEST-ONLY|SPECIMEN|王明华|郑小秋/, [ row.checkout, MarketingEvent.pluck(:facts, :result), Log.pluck(:details) ].to_s)
  end

  test "one member reduction or one coupon, preserve points if the coupon disallows stacking" do
    admin = create_authorized_admin!(username: "pricing", role: "operator")
    level = { "code" => "silver", "name" => "银卡", "rank" => 1, "enabled" => true, "auto" => true, "count" => 3,
      "minimum" => 18000, "discount" => 1000, "services" => [ @service.code ], "overrides" => {} }
    Memberships::Rules.publish!(actor: admin, version: 0, basis: "count", mode: "difference", reason: "开通", levels: [ level ])
    Memberships::Account.write(@buyer, actor: admin, action: :gift) do |account|
      account.gift!(code: "silver", reason: "回访", expected: account.revision, key: "gift")
    end
    grant_points(3000)
    coupon = voucher(stack: false)
    member = @intake.preview(**@input, choice: "member", use_points: true)
    assert_equal 16020, member.terms["payable"]
    assert_equal 16800, @intake.preview(**@input, choice: "coupon", coupon_id: coupon.id).terms["payable"]
    assert_raises(Marketing::Error) { @intake.preview(**@input, choice: "member", coupon_id: coupon.id) }
    assert_raises(Marketing::Error) { @intake.preview(**@input, choice: "coupon", coupon_id: coupon.id, use_points: true) }
    row = @intake.record!(**@input, ticket: member.ticket)
    assert_equal %w[member points], row.checkout["discounts"].pluck("kind")
    assert_equal "available", coupon.reload.status
  end

  test "verified comparison separates card use, single payment and inability reasons without writes" do
    grant_points(1500)
    coupon = voucher
    card = pass_card
    later = pass_card(deadline: @at + 3.days)
    choices = @intake.options(**@input)
    assert_equal [ card.id, later.id ], choices[:cards].map { |q| q.terms["card_id"] }
    assert_equal [ 1, 0 ], choices[:cards].first.terms.values_at("units", "payable")
    best = choices[:cash].first
    assert_equal [ coupon.id, 1500, 15300 ], best.terms.values_at("coupon_id", "points", "payable")
    refute best.terms.key?("commission")
    assert_empty Order.all
    assert_equal "available", coupon.reload.status
    assert_empty card.pass_entries
    assert_equal 0, Points::Book.read(@buyer).held
    assert_equal 15300, @intake.record!(**@input, ticket: best.ticket).amount_due
  end

  test "sale closure leaves purchased cards usable, and a changed staff account invalidates a signed price" do
    pass_card
    @values[:requested_taker_id] = @taker.id
    old = @intake.preview(**@input)
    @taker.update!(user: @other)
    assert_raises(Appointments::Pricing::Changed) { @intake.record!(**@input, ticket: old.ticket) }
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    @values[:service_version] = @service.lock_version
    assert_raises(Catalog::Error) { @intake.preview(**@input) }
    choices = @intake.options(**@input)
    assert_empty choices[:cash]
    assert_equal 0, @intake.record!(**@input, ticket: choices[:cards].sole.ticket).amount_due
  end

  test "a card belongs to the holder, checks scheduled start, holds but never activates or assigns" do
    card = pass_card(deadline: @at)
    args = { choice: "card", card_id: card.id, bucket: "office" }
    assert_raises(Marketing::Error) { @intake.preview(**@input, **args) }
    card.update!(activate_by: @at + 1.minute)
    assert_raises(Marketing::Error) { @intake.preview(**@input, **args.merge(bucket: "other")) }
    assert_raises(Marketing::Error) { @intake.preview(**@input, **args, use_points: true) }
    assert_raises(Marketing::Error) { @intake.preview(key: "unknown", values: @values.merge(at: nil), **args) }
    @input[:values] = @values.merge(patient_id: @same.id, requested_taker_id: @taker.id)
    quote = @intake.preview(**@input, **args)
    assert_equal [ 1, 1, 0 ], quote.terms.values_at("remaining", "units", "payable")
    card.update!(holder: @other)
    assert_raises(Marketing::Error) { @intake.record!(**@input, ticket: quote.ticket) }
    card.update!(holder: @buyer)
    row = @intake.record!(**@input, ticket: quote.ticket)
    assert_equal "pending_settlement", row.status
    assert_equal "unpaid", row.payment_status
    assert_equal 0, row.amount_due
    assert_nil row.expires_at
    assert_nil row.taker_id
    assert_nil row.details.dig("assignment", "hold")
    assert_nil card.reload.activated_at
    assert_equal "held", card.pass_entries.sole.state
    assert_raises(Marketing::Pending) { Marketing::Passes.use!(entry: card.pass_entries.sole, outcome: "closed") }
    assert_raises(Marketing::Pending) { Marketing::Passes.use!(entry: card.pass_entries.sole, outcome: "confirmed", at: Time.current) }
    assert_equal 0, card.remaining["office"]
    assert_equal row, @intake.record!(**@input, ticket: quote.ticket)
    assert_empty MarketingEvent.where(kind: "checkout")
    assert_empty PointOperation.all
  end

  test "zero after points or a coupon is priced but is not a payment or a settled order" do
    @service.update!(rules: @service.rules.merge("points" => { "cap" => 100 }))
    @values[:service_version] = @service.lock_version
    grant_points(18800)
    first = @intake.preview(**@input, use_points: true)
    row = @intake.record!(**@input, ticket: first.ticket)
    assert_equal 18800, Points::Book.read(@buyer).held
    assert_nil PointOperation.find_by!(kind: "hold").deadline
    args = { key: "second", values: @values.merge(patient_id: @same.id) }
    second = @intake.preview(**args, choice: "coupon", coupon_id: voucher(18800).id)
    other = @intake.record!(**args, ticket: second.ticket)
    [ row, other ].each do |r|
      assert_equal [ 0, nil, "pending_settlement", "unpaid" ], [ r.amount_due, r.expires_at, r.status, r.payment_status ]
      assert_not r.payment_open?
    end
  end

  test "coordination retains the original price, invalidates stale benefits, reserves the agreed worker and excludes this order" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 40, "payment_minutes" => 12))
    row = record(@a, "waiting", at: @at + 3.hours, accept_coordination: true)
    user = Appointments::CoordinatedCheckout.new(@b)
    desk = create_authorized_admin!(username: "desk", role: "customer_service")
    flow = Appointments::Coordination
    assert_raises(Patients::Denied) { Appointments::CoordinatedCheckout.new(desk) }
    assert_raises(Appointments::Coordination::Stale) { user.preview(row.id, version: row.lock_version) }
    choice = flow.options(desk, row.id, version: row.lock_version, at: @at).sole
    row = flow.propose!(desk, row.id, version: row.lock_version, ticket: choice.ticket)
    offer = flow.receive!(@b, row.id, version: row.lock_version)
    row = flow.respond!(@b, row.id, version: offer.version, decision: :agree)
    version = row.lock_version
    @service.update!(price: 21000)
    coupon = voucher
    selected = user.preview(row.id, version: version, choice: "coupon", coupon_id: coupon.id)
    assert_equal 16800, selected.terms["payable"]
    assert_nil row.amount_due
    assert_nil row.expires_at
    coupon.update!(state: "used")
    assert_raises(Marketing::Error) { user.confirm!(row.id, version: version, ticket: selected.ticket) }
    assert_nil row.reload.amount_due
    replacement = user.options(row.id, version: version)[:cash].first
    previous = @settings.settings
    @settings.update!(settings: previous.except("verify_mobile"))
    assert_raises(Appointments::Intake::Invalid) { user.confirm!(row.id, version: version, ticket: replacement.ticket) }
    @settings.update!(settings: previous)
    assert_raises(Patients::Denied) do
      Appointments::CoordinatedCheckout.new(@c).confirm!(row.id, version: version, ticket: replacement.ticket)
    end
    @taker.update!(status: 4)
    assert_raises(Appointments::Matching::Conflict) { user.confirm!(row.id, version: version, ticket: replacement.ticket) }
    @taker.update!(status: 1)
    confirmed = user.confirm!(row.id, version: version, ticket: replacement.ticket)
    assert_equal row.id, confirmed.id
    assert_equal @apps.first, confirmed.app
    assert_equal @at, confirmed.scheduled_at
    assert_equal 18800, confirmed.amount_due
    assert_in_delta 12.minutes, confirmed.expires_at - Time.current, 2
    assert_equal "held", confirmed.details.dig("assignment", "hold", "status")
    assert_equal "checkout", confirmed.coordination["state"]
    assert_nil confirmed.taker_id
    assert_equal confirmed, user.confirm!(row.id, version: version, ticket: replacement.ticket)
    assert_empty TakerAvailability.for_day(taker: @taker, service: @service, hospital_id: @hospital.id, date: @at.to_date).ranges
  end

  test "a late cash hold survives an unresolved payment and only verified closure permits one release" do
    grant_points(1000)
    coupon = voucher
    @values[:requested_taker_id] = @taker.id
    offer = @intake.preview(**@input, choice: "coupon", coupon_id: coupon.id, use_points: true)
    order = @intake.record!(**@input, ticket: offer.ticket)
    order.update!(payment_status: "paying")
    travel_to(order.expires_at + 2.minutes) do
      assert_raises(Marketing::Pending) { Appointments::Reservation.sync!(order.id) }
      assert_raises(Marketing::Pending) { Marketing::Checkout.settle!(user: @buyer, number: order.order_no, outcome: "closed", cents: 0) }
      assert_raises(Marketing::Pending) { Marketing::Coupons.settle!(user: @buyer, coupon: coupon, number: order.order_no, outcome: "closed") }
      assert_raises(Marketing::Pending) do
        Points::Ledger.new(@buyer).settle!(key: "premature", hold: PointOperation.find_by!(kind: "hold"), outcome: :closed)
      end
      assert_equal :payment_unknown, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
      assert_equal 1000, Points::Book.read(@buyer).held
      assert_equal "held", coupon.reload.state
      # Isolated future receiver facts. No payment or close event is sent.
      order.update!(status: "cancelled", payment_status: "closed")
      2.times do
        assert_equal "released", Appointments::Reservation.sync!(order.id)
        Marketing::Checkout.settle!(user: @buyer, number: order.order_no, outcome: "closed", cents: 0)
      end
      assert_equal 0, Points::Book.read(@buyer).held
      assert_equal "available", coupon.reload.status
      assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    end
  end

  test "handoff requires the actual invitation for the same staff, without an intermediate gap" do
    row = record(requested_taker_id: @taker.id)
    row.update!(status: "pending_confirmation", payment_status: "paid", paid: row.payable, paid_at: Time.current)
    assert_raises(Marketing::Pending) { Appointments::Reservation.sync!(row.id) }
    assert_equal :held, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
    row.update!(taker: @taker, details: row.details.deep_merge("assignment" => { "status" => "invited" }))
    2.times { assert_equal "converted", Appointments::Reservation.sync!(row.id) }
    assert_equal :invited, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
  end

  test "untimed and platform requests do not reserve a person and a legacy number alone cannot open payment" do
    assert_nil record.details.dig("assignment", "hold")
    no_time = record(@b, "unknown", at: nil, requested_taker_id: @taker.id)
    assert_nil no_time.details.dig("assignment", "hold")
    assert_empty Appointments::Calendar.for(taker_ids: [ @taker.id ])
    old = no_time.dup
    old.checkout = nil
    old.expires_at = nil
    refute old.payment_open?
    refute Appointments::Coordination.open?(old)
  end

  test "stale points, tampered fields and an audit failure cannot leave partial benefits" do
    coupon = voucher
    grant_points(1200)
    @values[:requested_taker_id] = @taker.id
    args = { choice: "coupon", coupon_id: coupon.id, use_points: true }
    first = @intake.preview(**@input, **args)
    grant_points(300)
    assert_raises(Marketing::Error) { @intake.record!(**@input, ticket: first.ticket) }
    fresh = @intake.preview(**@input, **args)
    assert_raises(Marketing::Error) { @intake.record!(key: "switched", values: @values, ticket: fresh.ticket) }
    fail_audit = ->(row) { raise "rollback" if row.action == "appointment.record" }
    begin
      Log.set_callback(:create, :before, fail_audit)
      assert_raises(RuntimeError) { @intake.record!(**@input, ticket: fresh.ticket) }
    ensure
      Log.skip_callback(:create, :before, fail_audit)
    end
    assert_equal 0, Points::Book.read(@buyer).held
    assert_equal "available", coupon.reload.status
    assert_empty Order.all
    assert_empty MarketingEvent.where(kind: "checkout")
  end
end
