require "test_helper"
require_relative "../support/marketing_setup"

class MarketingBenefitsTest < ActiveSupport::TestCase
  include MarketingSetup
  C = Marketing::Coupons
  P = Marketing::Passes
  Checkout = Marketing::Checkout
  setup { setup_marketing }
  teardown { restore_marketing }

  test "locked coupon scope, hold, release, late replay, return and one authorized replacement" do
    row = offer("coupon")
    coupon = issue(row)
    assert_equal coupon, issue(row)
    Catalog.source.rows << Catalog::Item.new("later", "新增", @category.id, true)
    Catalog.policy = nil
    assert_raises(Marketing::Error) { issue(row, "other") }
    lines = [ { item: "P1", cents: 20_000 } ]
    assert_equal 2000, C.quote(coupon: coupon, user: @user, lines: lines)[:discount]
    [ { item: "later" }, { plan: 1 }, { item: "X" } ].each do |outside|
      assert C.quote(coupon: coupon, user: @user, lines: [ outside.merge(cents: 20_000), { item: "P1", cents: 500 } ])[:error]
    end
    C.hold!(coupon: coupon, user: @user, lines: lines, number: "one")
    assert_raises(Marketing::Pending) { C.settle!(coupon: coupon, user: @user, number: "one", outcome: "unknown") }
    assert_equal "held", coupon.reload.state
    C.settle!(coupon: coupon, user: @user, number: "one", outcome: "closed")
    C.hold!(coupon: coupon, user: @user, lines: lines, number: "two")
    C.settle!(coupon: coupon, user: @user, number: "one", outcome: "closed")
    assert_equal "held", coupon.reload.state
    assert_raises(Marketing::Denied) { C.return!(coupon: coupon, user: @other, number: "two", refund: "R2") }
    C.settle!(coupon: coupon, user: @user, number: "two", outcome: "paid")
    travel 11.days do
      2.times { C.return!(coupon: coupon, user: @user, number: "two", refund: "R2") }
      assert_equal "expired", coupon.reload.state
      deadline = 1.day.from_now
      2.times { C.replace!(coupon: coupon, user: @user, number: "two", actor: @actor, reason: "已核实", expires_at: deadline) }
      assert_equal 1, Coupon.where(replacement_for: coupon).count
      assert_equal "replaced", coupon.reload.state
    end
  end

  test "fixed duration, newcomer source and a standalone shop campaign" do
    Memberships.policy = Points.policy = Marketing.plans = nil
    Marketing.coupons = ShopIncentives
    row = offer("coupon", scope: "all", minimum: "0", period: "fixed", start: Date.current.iso8601, finish: Date.tomorrow.iso8601)
    data = { offer: row, user: @user, app: @origin_app, source: "newcomer" }
    assert_raises(Marketing::Denied) { C.issue!(**data, number: "fake") }
    coupon = C.issue!(**data, number: "first-purchase.#{@user.id}")
    assert_equal 500, C.quote(coupon: coupon, user: @user, lines: [ { item: "P5", cents: 500 } ])[:discount]
    assert_raises(Marketing::Denied) { C.issue!(**data.merge(user: @other), number: "first-purchase.#{@other.id}") }
    Marketing.coupons = nil
    assert @user.business_history?
    assert @origin_app.business_reference_reason
    assert_raises(Marketing::Denied) { issue(row, "closed") }
    assert_equal 1, Coupon.count
  end

  test "quote both exclusive paths, hold and settle exactly once with actual database balances" do
    level = { "name" => "金卡", "code" => "gold", "rank" => 1, "auto" => true, "count" => 1, "enabled" => true,
      "minimum" => 10_000, "discount" => 1000 }
    Memberships::Rules.publish!(actor: @actor, basis: "count", mode: "full", levels: [ level ], version: 0, reason: "设置")
    Memberships::Account.write(@user, actor: @actor, action: :gift) do |a|
      a.gift!(code: "gold", reason: "测试", expected: a.revision, key: "gold")
    end
    coupon = issue(offer("coupon"))
    Points::Ledger.new(@user).grant!(key: "grant", number: "01", source: "shop", amount: 3000, remark: "奖励")
    member = { user: @user, item: "P1", cents: 20_000, choice: "member" }
    voucher = member.merge(choice: "coupon", coupon: coupon)
    3.times do
      assert_equal 17_100, Checkout.preview(**member)["payable"]
      assert_equal 18_000, Checkout.preview(**voucher)["payable"]
    end
    assert_equal 1, PointOperation.count
    assert_equal "available", coupon.reload.state
    args = member.merge(app: @origin_app, expected: Checkout.preview(**member), deadline: 1.hour.from_now, number: "A1")
    assert_raises(Marketing::Error) { Checkout.confirm!(**args.merge(cents: 19_999)) }
    2.times { Checkout.confirm!(**args) }
    assert_equal 1900, Points::Book.read(@user).held
    assert_equal @origin_app.appid, PointOperation.find_by!(kind: "hold").appid
    now = Time.current
    assert_raises(Marketing::Error) { Checkout.settle!(user: @user, number: "A1", outcome: "paid", cents: 10, paid_at: now) }
    2.times { Checkout.settle!(user: @user, number: "A1", outcome: "paid", cents: 17_100, paid_at: now) }
    assert_equal 1100, @user.reload.points
    back = { user: @user, number: "A1", outcome: "success", responsibility: "shop" }
    assert_raises(Marketing::Pending) { Checkout.refund!(**back.merge(outcome: "unknown"), refund: "R", cents: 0) }
    2.times { Checkout.refund!(**back, refund: "R1", cents: 9000) }
    assert_equal 2100, @user.reload.points
    assert_raises(Marketing::Error) { Checkout.refund!(**back, refund: "R2", cents: 8101) }
    Checkout.refund!(**back, refund: "R2", cents: 8100)
    assert_equal 3000, @user.reload.points
    Checkout.confirm!(**voucher, expected: Checkout.preview(**voucher), deadline: 1.hour.from_now, number: "A2")
    assert_equal "held", coupon.reload.state
    assert_equal 0, Points::Book.read(@user).held
    Checkout.settle!(user: @user, number: "A2", outcome: "closed", cents: 0)
    assert_equal "available", coupon.reload.state
  end

  test "only a selected plan coupon can reduce the purchase, and only actual payment earns rewards" do
    plan = offer("plan")
    plain = issue(offer("coupon", scope: "all", minimum: "0"))
    purchase = { offer: plan, user: @user, version: 0, number: "pass1" }
    assert_raises(Marketing::Error) { P.reserve!(**purchase, coupon: plain) }
    coupon = issue(offer("coupon", scope: "plans", plans: [ plan.id ], minimum: "0"), "selected")
    order = P.reserve!(**purchase, coupon: coupon)
    assert_equal 1000, order.snapshot["due"]
    P.settle!(purchase: order, outcome: "closed", cents: 0)
    assert_equal "available", coupon.reload.status
    order = P.reserve!(**purchase.merge(number: "pass2"), coupon: coupon)
    assert_raises(Marketing::Error) { P.settle!(purchase: order, outcome: "paid", cents: 3000, paid_at: Time.current) }
    assert_equal "held", coupon.reload.status
    P.settle!(purchase: order, outcome: "paid", cents: 1000, paid_at: Time.current)
    assert_equal "used", coupon.reload.status
    assert_equal 10, @user.reload.points
    assert_equal 1000, Memberships::Account.read(@user).progress["amount"]
  end

  test "single payment, activation, actual beneficiary and returns, without re-awarding points" do
    plan = offer("plan")
    purchase = reserve(plan)
    now = Time.current
    assert_raises(Marketing::Pending) { P.settle!(purchase: purchase, outcome: "unknown", cents: 0) }
    assert_raises(Marketing::Error) { P.settle!(purchase: purchase, outcome: "paid", cents: 99, paid_at: now) }
    2.times { P.settle!(purchase: purchase, outcome: "paid", cents: 3000, paid_at: now) }
    assert_equal 1, PassCard.count
    card = purchase.reload.pass_card
    assert_equal "inactive", card.status
    assert_equal 30, @user.reload.points
    assert_equal 3000, Memberships::Account.read(@user).progress["amount"]
    assert_nil P.preview(card: card, user: @user, bucket: "任选", item: "P1")
    args = { card: card, user: @user, bucket: "任选", beneficiary: @other }
    hold = P.hold!(**args, item: "P1", number: "cancel")
    P.use!(entry: hold, outcome: "closed")
    assert_nil card.reload.activated_at
    use = P.hold!(**args, item: "P2", number: "complete")
    assert_equal({ "任选" => 1, "单项" => 1 }, card.reload.remaining)
    time = Time.current
    2.times { P.use!(entry: use, outcome: "confirmed", at: time) }
    assert card.reload.activated_at
    assert_equal 1, Memberships::Account.read(@other).progress["count"]
    assert_equal 0, @other.reload.points
    2.times { P.return_use!(entry: use, review_actor: @actor, reason: "取消") }
    assert_equal 0, Memberships::Account.read(@other).progress["count"]
    assert_equal 2, card.reload.remaining["任选"]
    P.extend!(card: card, user: @user, number: "extend", until_time: 90.days.from_now, actor: @actor, reason: "补期")
    travel 70.days do
      assert_equal "active", card.reload.status
    end
  end

  test "partial refund reservations survive unknown outcomes and only successful slices consume units" do
    plan = offer("plan", stock: "1")
    card = buy(plan)
    assert_raises(Marketing::Error) { reserve(plan, "next", user: @other) }
    data = { card: card, user: @user, units: 1, bucket: "任选", cents: 1000 }
    entry = P.request_refund!(**data, number: "bad")
    assert_raises(Marketing::Pending) { P.resolve_refund!(entry: entry, outcome: "unknown", cents: 0) }
    assert_equal 1, card.reload.remaining["任选"]
    P.resolve_refund!(entry: entry, outcome: "failed", cents: 0)
    assert_equal 2, card.reload.remaining["任选"]
    %w[任选 单项 任选].each_with_index do |bucket, i|
      part = P.request_refund!(**data.merge(bucket: bucket), number: "refund#{i}")
      2.times { P.resolve_refund!(entry: part, outcome: "success", cents: 1000) }
      assert_equal 20 - i * 10, @user.reload.points
      assert_equal 2000 - i * 1000, Memberships::Account.read(@user).progress["amount"]
    end
    assert_equal "refunded", card.reload.status
    assert reserve(plan, "next", user: @other)
  end

  test "shop delivery and home visit use the same scoped services with separate policies" do
    Catalog.source.kind = "product"
    product = Category.create!(kind: "product", name: "生活")
    Catalog.source.rows = [ Catalog::Item.new("sku", "同名", product.id, true) ]
    Marketing.plans = Marketing.coupons = ShopIncentives
    Points.policy = Memberships.policy = nil
    offer_attrs = { category_id: product.id.to_s, minimum: "0" }
    ticket = issue(offer("coupon", **offer_attrs))
    assert C.quote(coupon: ticket, user: @user, lines: [ { item: "P1", cents: 500 } ])[:error]
    assert_equal 500, C.quote(coupon: ticket, user: @user, lines: [ { item: "sku", cents: 500 } ])[:discount]
    plan = offer("plan", price: "20", stock: "1", groups: { "0" => { title: "任选", units: "2", items: [ "sku" ] } })
    card = buy(plan)
    reservation = P.hold!(card: card, user: @user, item: "sku", bucket: "任选", number: "pickup")
    assert_nil card.reload.activated_at
    viewer = Admin.create!(role: "operator", username: "shop_viewer")
    assert_raises(Marketing::Denied) { P.use!(entry: reservation, outcome: "confirmed", at: Time.current, actor: viewer, reason: "签收") }
    P.use!(entry: reservation, outcome: "confirmed", at: Time.current, actor: @actor, reason: "签收")
    assert card.reload.activated_at
    P.return_use!(entry: reservation, actor: @actor, reason: "退货")
    args = { card: card, user: @user, bucket: "任选", units: 2, number: "return", cents: 2000, reason: "商品退回" }
    assert_raises(Marketing::Denied) { P.request_refund!(**args, actor: viewer) }
    refund = P.request_refund!(**args, actor: @actor)
    P.resolve_refund!(entry: refund, outcome: "success", cents: 2000)
    assert_equal "refunded", card.reload.status
    assert_raises(Marketing::Error) { reserve(plan, "next", user: @other) }
    assert_equal 0, card.remaining["任选"]
    assert_equal 0, PointOperation.count
  end

  test "preserve issued scope and paid groups across shutdown, edits, expiry and guarded rollback" do
    plan = offer("plan", activate_days: "1")
    card = buy(plan)
    prior = card.pass_purchase.snapshot
    rules = plan_fields.merge(price: "90", enabled: "0").deep_stringify_keys
    Marketing::Configuration.save!(plan, rules, actor: @actor)
    assert_raises(Marketing::Error) { reserve(plan, "again", user: @other) }
    Marketing.plans = nil
    assert_raises(Marketing::Denied) { P.preview(card: card, user: @user, item: "P1", bucket: "任选") }
    Marketing.plans = DemoIncentives
    assert_equal prior, card.reload.pass_purchase.snapshot
    travel 2.days do
      assert_equal "expired", card.status
      assert_raises(Marketing::Error) { P.hold!(card: card, user: @user, item: "P1", bucket: "任选", number: "late") }
    end
    assert @user.business_history?
    require Rails.root.join("db/migrate/20261221083000_create_marketing_benefits")
    assert_raises(ActiveRecord::IrreversibleMigration) { CreateMarketingBenefits.new.down }
    assert_equal 1, PassPurchase.count
  end

  test "failed review and final payment notification roll back all linked effects" do
    order = reserve(offer("plan"))
    time = Time.current
    Points.policy = nil
    assert_raises(Points::Denied) { P.settle!(purchase: order, outcome: "paid", cents: 3000, paid_at: time) }
    assert_equal "reserved", order.reload.state
    assert_empty MembershipRecord.all
    assert_empty PassCard.all
    Points.policy = ShopPoints
    card = P.settle!(purchase: order, outcome: "paid", cents: 3000, paid_at: time)
    entry = P.hold!(card: card, user: @user, bucket: "单项", item: "P3", number: "visit")
    P.use!(entry: entry, outcome: "confirmed", at: Time.current)
    viewer = Admin.create!(role: "operator", username: "reviewer")
    assert_raises(Memberships::Denied) { P.return_use!(entry: entry, review_actor: viewer, reason: "撤销") }
    assert_equal "confirmed", entry.reload.state
    assert_equal 0, card.reload.remaining["单项"]
  end

  test "uncategorized service directory works without other optional modules" do
    Points.policy = Memberships.policy = Marketing.coupons = Marketing.checkout = Catalog.policy = nil
    Catalog.source.kind = nil
    Marketing.plans = ShopIncentives
    card = buy(offer("plan", category_id: nil))
    assert_equal 2, card.remaining["任选"]
    assert_empty PointOperation.all
    assert_empty MembershipRecord.all
    Marketing.plans = Catalog.source = nil
    Marketing.coupons = ShopIncentives
    coupon = issue(offer("coupon", scope: "all", minimum: "0"))
    assert_equal "available", coupon.status
    assert_raises(Marketing::Denied) { P.preview(card: card, user: @user, bucket: "任选", item: "P1") }
  end

  test "standalone shop passes, withdrawal, timeout, old token and owner after gift" do
    Memberships.policy = Points.policy = Marketing.coupons = nil
    Marketing.plans = ShopIncentives
    card = buy(offer("plan", activation: "purchase"))
    first = P.gift!(card: card, user: @user, number: "g1", deadline: 1.hour.from_now)
    assert_equal "gifting", card.reload.status
    assert_raises(Marketing::Error) { P.hold!(card: card, user: @user, number: "H", bucket: "任选", item: "P1") }
    P.withdraw!(card: card, user: @user, number: "g1")
    second = P.gift!(card: card, user: @user, number: "g2", deadline: 1.hour.from_now)
    assert_raises(Marketing::Denied) { P.receive!(token: first, user: @other) }
    travel 2.hours do
      assert_raises(Marketing::Denied) { P.receive!(token: second, user: @other) }
      assert_equal "active", card.reload.status
      token = P.gift!(card: card, user: @user, number: "g3", deadline: 1.hour.from_now)
      P.receive!(token: token, user: @other)
    end
    assert_equal @user, card.reload.pass_purchase.user
    assert_equal @other, card.holder
    assert_equal 1, PassCard.count
    assert_equal 0, PointOperation.count
    assert_equal 0, MembershipRecord.count
    assert_raises(Marketing::Denied) { P.hold!(card: card, user: @user, number: "H", bucket: "任选", item: "P1") }
    Marketing.plans = nil
    assert @other.business_history?
    assert_raises(Marketing::Denied) { P.hold!(card: card, user: @other, number: "H", bucket: "任选", item: "P1") }
  end
end
