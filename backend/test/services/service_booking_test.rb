require "test_helper"

class ServiceBookingTest < ActiveSupport::TestCase
  setup do
    @category = Category.create!(name: "门诊", kind: "service")
    @row = Service.create!(name: "门诊陪诊", category: @category, price: 20_000, duration: 120,
      enabled: true, rules: { "no_skill_required" => true, "requires_presence" => true })
  end

  test "closed sales exclude the service from new sales but preserve existing card redemption" do
    @row.update!(rules: @row.rules.merge("sale_closed" => true))
    refute Catalog.options.items.key?(@row.code)
    assert_raises(Catalog::Error) { @row.bookable! }
    assert @row.bookable!(redemption: true)
  end

  test "a stored entitlement cannot bypass suspension" do
    @row.update!(enabled: false)
    assert_raises(Catalog::Error) { @row.bookable!(redemption: true) }
  end

  test "city coverage, advance minutes, last day and overtime are checked together" do
    city = Area.create!(src: "local", src_id: 9100, fullname: "杭州市", name: "杭州", enabled: true)
    district = Area.create!(src: "local", src_id: 9101, fullname: "西湖区", name: "西湖", parent: city)
    hospital = Hospital.create!(area: district, name: "西湖院区", address: "文一路", enabled: true)
    booking = Setting.create!(key: "booking", settings: { "hospital_enabled" => true })
    @row.update!(rules: @row.rules.merge("advance_booking" => 60, "overtime" => { "unit_cents" => 5000, "unit_minutes" => 30 }))
    now = Time.zone.local(2026, 12, 17, 23, 15)
    quote = ->(at) { ServiceBooking.check!(service: @row, at: at, now: now, hospital_id: hospital.id, overtime_units: 2) }
    assert_raises(Catalog::Error) { quote.call(now + 60.minutes) }
    booking.update!(settings: booking.settings.merge("max_days" => 7))
    assert_raises(Catalog::Error) { quote.call(now + 59.minutes) }
    assert_equal 10_000, quote.call(now + 60.minutes)["extra_cents"]
    assert_equal 20_000, quote.call(now + 7.days)["price"]
    assert_raises(Catalog::Error) { quote.call((now + 8.days).beginning_of_day) }
    city.update!(enabled: false)
    assert_raises(Catalog::Error) { quote.call(now + 7.days) }
  end

  test "an occupied category cannot move or retire and current prices never rewrite legacy codes" do
    assert_not @category.update(state: "disabled")
    assert_not @row.update(code: "renamed")
    @row.reload.update!(name: "改名", rules: @row.rules.merge("points" => { "redeem" => false, "reward" => 0 }))
    assert_equal "改名", Catalog.options.items[@row.code].name.split.first
    refute @row.points_rule["redeem"]
    assert_equal 0, @row.points_rule["reward"]
    assert_equal 100, @row.points_rule["per_yuan"]
  end
end
