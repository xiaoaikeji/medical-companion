require "test_helper"

class PeizhenPointEventsTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.local(2026, 12, 16, 23, 55)
    @buyer = User.create!(platform: "wechat")
    @ledger = Points::Ledger.new(@buyer)
  end

  test "reward formula uses net cents once, no points for free or disabled rewards" do
    assert_equal 99, PeizhenPoints.reward(9990, 1)
    assert_equal 499, PeizhenPoints.reward(24_999, 2)
    assert_equal 0, PeizhenPoints.reward(0, 2)
    assert_equal 0, PeizhenPoints.reward(24_999, 0)
    assert_raises(Points::Error) { PeizhenPoints.reward(-1, 1) }
    app = App.create!(provider: "wechat", appid: "unbound")
    assert_raises(Points::Denied) { PeizhenPoints.completed!(buyer: @buyer, app: app, number: "1", net_cents: 100) }
    assert_empty PointEntry.all
  end

  test "refund shortfall can only be made by a reversal and is consumed before the next expiry" do
    original = grant(100, "a")
    spend(80, "paid")
    assert_totals(20, 20)
    2.times { revoke(original, 100, "R1") }
    assert_totals(-80, 0)
    assert_raises(Points::Error) { revoke(original, 1, "R2") }
    assert_raises(Points::Error) { hold(1, "invalid") }
    fresh = grant(120, "b", days: 1)
    assert_totals(40, 40)
    assert_equal 40, book.batches.fetch(fresh.entries.sole.id).free
    grant(500, "permanent", days: 0)
    travel 2.days
    2.times { PointExpiryWorker.new.perform }
    assert_totals(500, 500)
    assert_equal [ 100, -80, -100, 120, 500, -40 ], entries.pluck(:points)
    puts "shortfall -> #{entries.pluck(:points, :balance).inspect}"
  end

  test "cross-batch offsets and partial refunds cannot expire twice" do
    a = grant(100, "a")
    spend(100, "use")
    b = grant(100, "b", days: 1)
    assert_equal 40, PeizhenPoints.suggested_recovery(grant: a, net_cents: 5000, rate: 1, waived: 10)
    revoke(a, 50, "part")
    assert_equal 50, PeizhenPoints.suggested_recovery(grant: a, net_cents: 0, rate: 1)
    second = revoke(a, 50, "rest")
    assert_equal a.entries.sole.id, second.entries.sole.source_id
    assert_equal({ b.entries.sole.id.to_s => 50 }, second.reload.allocation)
    grant(60, "c")
    travel 2.days
    @ledger.expire!
    assert_totals(60, 60)
    assert_empty entries.where(kind: "expire")
  end

  test "already expired share excluded, refund of a spent lot offsets debt first" do
    a = grant(100, "a", days: 1)
    used = spend(40, "paid")
    travel 2.days
    @ledger.expire!
    assert_equal 40, PeizhenPoints.suggested_recovery(grant: a, net_cents: 0, rate: 1)
    assert_raises(Points::Error) { revoke(a, 100, "excess") }
    revoke(a, 40, "adjusted")
    assert_totals(-40, 0)
    back(used, 40, "credit")
    assert_totals(0, 0)
    travel 8.days
    @ledger.expire!
    assert_totals(0, 0)
    assert_equal [ -60 ], entries.where(kind: "expire").pluck(:points)
  end

  test "reserved before midnight, paid on time, delayed notification settles exactly once" do
    grant(100, "a", days: 1)
    travel 23.hours + 59.minutes
    lock = hold(60, "reservation")
    travel 10.minutes
    2.times { PointExpiryWorker.new.perform }
    assert_totals(60, 0, 60)
    assert_raises(Points::Pending) { @ledger.settle!(key: "unknown", hold: lock, outcome: :unknown) }
    2.times { @ledger.settle!(key: "success", hold: lock, outcome: :paid, paid_at: lock.deadline - 2.minutes) }
    assert_totals(0, 0)
    assert_equal [ 100, -40, -60 ], entries.pluck(:points)
    puts "late notification -> #{entries.pluck(:kind, :points, :balance).inspect}"
  end

  test "only established non-payment releases the expired hold, recovery waits for resolution" do
    a = grant(100, "a", days: 1)
    lock = hold(60, "reserve")
    assert_raises(Points::Pending) { revoke(a, 100, "pending") }
    travel 2.days
    assert_raises(Points::Pending) { @ledger.settle!(key: "pending", hold: lock, outcome: :unknown) }
    @ledger.expire!
    assert_totals(60, 0, 60)
    2.times { @ledger.settle!(key: "closed", hold: lock, outcome: :closed) }
    @ledger.expire!
    assert_totals(0, 0)
    assert_equal [ -40, -60 ], entries.where(kind: "expire").pluck(:points)
    assert_equal 0, PeizhenPoints.suggested_recovery(grant: a, net_cents: 0, rate: 1)
  end

  test "recovery cannot skip a disputed expired reservation and take a different grant" do
    original = grant(100, "a", days: 1)
    reservation = hold(60, "reserved")
    grant(100, "unrelated", days: 0)
    travel 2.days
    @ledger.expire!
    assert_totals(160, 100, 60)
    assert_raises(Points::Pending) { revoke(original, 60, "wait") }
    assert_totals(160, 100, 60)
    @ledger.settle!(key: "closed", hold: reservation, outcome: :closed)
    assert_totals(100, 100)
    assert_equal 0, PeizhenPoints.suggested_recovery(grant: original, net_cents: 0, rate: 1)
  end

  test "first user extension follows the root through split refunds and another spend" do
    grant(100, "a", days: 1)
    first = spend(100, "s1")
    travel 2.days
    assert_raises(Points::Pending) { back(first, 10, "unconfirmed", :unknown) }
    returned = back(first, 60, "r1")
    cutoff = 7.days.from_now
    assert_equal cutoff, returned.entries.sole.expires_at
    travel 6.days
    again = spend(60, "s2")
    assert_equal cutoff, back(first, 20, "r2").entries.sole.expires_at
    travel 2.days
    2.times { back(again, 60, "r3") }
    assert_totals(0, 0)
    assert_equal 60, PointOperation.find_by!(number: "r3").discarded.values.sum
    assert_raises(Points::Error) { back(again, 1, "repeat") }
    assert_equal 7.days.from_now, back(first, 20, "platform", :platform).entries.sole.expires_at
    assert_totals(20, 20)
    assert_raises(Points::Error) { back(first, 1, "excess") }
  end

  test "platform compensation does not consume user extension, active and permanent lots keep terms" do
    grant(30, "permanent", days: 0)
    short = grant(60, "short", days: 1)
    first = spend(90, "s1")
    assert_equal short.entries.sole.expires_at, back(first, 10, "r0").entries.sole.expires_at
    travel 2.days
    back(first, 20, "r1", :platform)
    travel 2.days
    portions = back(first, 60, "r2").entries
    assert_equal [ 30, 30 ], portions.map(&:points)
    assert_equal [ 7.days.from_now, nil ], portions.map(&:expires_at)
    assert_equal first.entries.map(&:id), portions.map(&:source_id)
  end

  test "zero balance keeps deletion and fan merge protection even after shutdown" do
    app = App.create!(provider: "wechat", app_type: "official_account", appid: "fan")
    UserApp.create!(app: app, user: @buyer, openid: "pure")
    options = { allowed_appids: [ app.appid ] }
    assert Wechat::FanUserMerger.pure_fan_user?(@buyer, **options)
    original = grant(50, "a")
    revoke(original, 50, "r")
    assert_totals(0, 0)
    Points.policy = nil
    refute Wechat::FanUserMerger.pure_fan_user?(@buyer, **options)
    assert @buyer.business_history?
    refute @buyer.destroy
    assert_equal "已有积分历史", @buyer.business_reference_reason
    assert_includes @buyer.errors[:base], "已有业务引用记录，不能删除用户"
  ensure
    Points.policy = PeizhenPoints
  end

  test "correction is a new linked opposite event, cash and held lots are not spent" do
    operator = create_authorized_admin!(username: "manual", role: "operator")
    adjust = lambda do |key, amount, id = nil|
      @ledger.adjust!(actor: operator, key: key, amount: amount.abs, correction_id: id,
        direction: amount.positive? ? "manual_add" : "manual_sub", remark: "纠正误发",
        revision: book.revision(Points::Settings.current))
    end
    system_grant = grant(50, "short", days: 1)
    added = adjust.call("add", 100)
    hold(30, "pending")
    assert_raises(Points::Error) { adjust.call("fail", -121) }
    assert_raises(Points::Denied) { @ledger.adjust!(actor: operator, key: "bad", amount: 100, direction: "revoke", remark: "越权", revision: "") }
    assert_raises(Points::Conflict) { adjust.call("wrong-direction", 100, added.id) }
    assert_raises(Points::Conflict) { adjust.call("wrong-amount", -99, added.id) }
    assert_raises(Points::Conflict) { adjust.call("system", -50, system_grant.id) }
    assert_totals(150, 120, 30)
    correction = adjust.call("correct", -100, added.id)
    assert_equal added.id, correction.reference_id
    assert_equal added.entries.sole.id, correction.entries.sole.source_id
    assert_equal 100, added.reload.entries.sole.points
    assert_totals(50, 20, 30)
    assert_raises(Points::Conflict) { adjust.call("repeat", -100, added.id) }
    assert_raises(Points::Conflict) { adjust.call("reverse-correction", 100, correction.id) }
    assert_totals(50, 20, 30)
  end

  test "A1 A2 A3 A4 expiry cutoff and cleanup cannot change recovery or debit another expired batch" do
    original = grant(100, "gift", days: 1)
    spend(40, "pay")
    grant(90, "independent", days: 0)
    grant(17, "other", days: 1)
    facts = { grant: original, net_cents: 0, rate: 1 }
    travel 1.day - 1.minute
    old = PeizhenPoints.suggested_recovery(**facts)
    assert_equal 100, old
    travel 1.minute
    quote = nil
    assert_no_difference [ "PointEntry.count", "PointOperation.count" ] do
      quote = PeizhenPoints.suggested_recovery(**facts)
      assert_equal 40, quote
      assert_raises(Points::Conflict) { PeizhenPoints.recover!(**facts, amount: old, number: "refund") }
    end
    2.times { PeizhenPoints.recover!(**facts, amount: quote, number: "refund") }
    assert_equal [ 100, -40, 90, 17, -60, -17, -40 ], entries.pluck(:points)
    assert_totals(50, 50)
    assert_equal 0, PeizhenPoints.suggested_recovery(**facts)
  end

  test "A1 A2 expired recovery rolls back with cleanup and retries only once" do
    original = grant(100, "gift", days: 1)
    spend(40, "pay")
    travel 1.day
    facts = { grant: original, net_cents: 0, rate: 1 }
    quote = PeizhenPoints.suggested_recovery(**facts)
    assert_equal 40, quote
    failure = ->(row) { raise ActiveRecord::RecordNotSaved if row.kind == "revoke" }
    PointEntry.set_callback(:create, :before, failure)
    begin
      assert_raises(ActiveRecord::RecordNotSaved) { PeizhenPoints.recover!(**facts, amount: quote, number: "R") }
    ensure
      PointEntry.skip_callback(:create, :before, failure)
    end
    assert_equal [ 100, -40 ], entries.pluck(:points)
    @ledger.expire!
    assert_equal quote, PeizhenPoints.suggested_recovery(**facts)
    2.times { PeizhenPoints.recover!(**facts, amount: quote, number: "R") }
    assert_totals(-40, 0)
  end

  test "A5 A6 A7 fully expired awards and unresolved holds do not create zero entries" do
    original = grant(100, "gift", days: 1)
    lock = hold(60, "lock")
    travel 1.day
    facts = { grant: original, net_cents: 0, rate: 1 }
    assert_equal 60, PeizhenPoints.suggested_recovery(**facts)
    assert_raises(Points::Pending) { PeizhenPoints.recover!(**facts, amount: 60, number: "R") }
    @ledger.settle!(key: "closed", hold: lock, outcome: :closed)
    gift = grant(100, "unused", days: 1)
    travel 1.day
    [ original, gift ].each do |row|
      assert_equal 0, PeizhenPoints.suggested_recovery(**facts, grant: row)
      assert_nil PeizhenPoints.recover!(**facts, grant: row, amount: 0, number: "R")
    end
    2.times { PointExpiryWorker.new.perform }
    assert_equal [ 100, -40, -60, 100, -100 ], entries.pluck(:points)
    assert_totals(0, 0)
  end

  test "a stale partial refund below the absolute cap is still rejected" do
    original = grant(100, "gift", days: 1)
    spend(70, "pay")
    facts = { grant: original, net_cents: 5000, rate: 1, waived: 10 }
    old = PeizhenPoints.suggested_recovery(**facts)
    assert_equal 40, old
    travel 1.day
    assert_raises(Points::Conflict) { PeizhenPoints.recover!(**facts, amount: old, number: "R") }
    quote = PeizhenPoints.suggested_recovery(**facts)
    assert_equal 10, quote
    PeizhenPoints.recover!(**facts, amount: quote, number: "R")
    assert_equal 50, PeizhenPoints.suggested_recovery(**facts, net_cents: 0)
  end

  private

  def entries = PointEntry.where(user: @buyer).order(:id)
  def book = Points::Book.read(@buyer)

  def assert_totals(balance, free, held = 0)
    current = book
    assert_equal [ balance, balance, free, held ], [ @buyer.reload.points, current.balance, current.available, current.held ]
  end

  def grant(amount, number, days: 365)
    @ledger.grant!(key: number, source: "service", number: number, amount: amount, days: days, remark: "完单")
  end

  def hold(amount, key)
    @ledger.hold!(key: key, source: "service", number: key, amount: amount, deadline: 10.minutes.from_now)
  end

  def spend(amount, key)
    @ledger.settle!(key: "paid-#{key}", hold: hold(amount, key), outcome: :paid, paid_at: Time.current)
  end

  def back(original, amount, key, party = :user)
    @ledger.return!(key: key, spend: original, amount: amount, number: key, responsibility: party, remark: "按原单返还")
  end

  def revoke(original, amount, key)
    @ledger.revoke!(key: key, grant: original, amount: amount, number: key, remark: "退款扣回")
  end
end
