require "test_helper"
require "timeout"

class PointConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @user = User.create!(platform: "wechat")
    @actors = 2.times.map { |i| create_authorized_admin!(username: "point_race_#{i}", role: "operator") }
  end

  teardown do
    Log.where(category: "points", target_type: "User", target_id: @user.id).delete_all
    PointEntry.where(user: @user).order(id: :desc).each { |e| PointEntry.where(id: e.id).delete_all }
    PointOperation.where(user: @user).order(id: :desc).each { |op| PointOperation.where(id: op.id).delete_all }
    @user.destroy!
    Setting.where(key: @actors.map { |actor| "admin_user_access:#{actor.id}" }).delete_all
    Admin.where(id: @actors).delete_all
    Setting.where(key: "points").delete_all
  end

  test "two duplicate additions, two competing withdrawals" do
    added = race { |_i, revision| post(@actors.first, "single", 100, revision) }
    assert_equal [ 100, 1, 1 ], state
    assert_equal added.first, added.last
    result = race { |i, revision| post(@actors[i], "deduct-#{i}", -80, revision) }
    assert_equal 1, result.count(:conflict)
    assert_equal [ 20, 2, 2 ], state
    assert_equal 20, Points::Book.read(@user).available
    puts "two connections, +100 twice / -80 twice: balance, entries, audits = #{state.inspect}"
  end

  test "concurrent corrections append one linked reversal and one audit" do
    original_id = post(@actors.first, "original", 100, Points::Book.read(@user).revision(Points::Settings.current))
    results = race do |i, revision|
      post(@actors[i], "correction-#{i}", -100, revision, correction_id: original_id)
    end
    assert_equal 1, results.count(:conflict)
    assert_equal results.excluding(:conflict).sole, PointOperation.where(reference_id: original_id).sole.id
    assert_equal [ 0, 2, 2 ], state
    assert_equal 0, Points::Book.read(@user).available
  end

  test "expiry and a confirmed refund serialize on the same account" do
    travel_to Time.current.change(usec: 0)
    ledger = Points::Ledger.new(@user)
    grant = ledger.grant!(key: "gift", number: "gift", source: "service", amount: 100, days: 1, remark: "完单")
    hold = ledger.hold!(key: "hold", number: "hold", source: "service", amount: 40, deadline: 1.hour.from_now)
    ledger.settle!(key: "pay", hold: hold, outcome: :paid, paid_at: Time.current)
    travel 1.day
    facts = { grant: grant, net_cents: 0, rate: 1 }
    quote = PeizhenPoints.suggested_recovery(**facts)
    race do |i, _|
      i.zero? ? ledger.expire! : PeizhenPoints.recover!(**facts, amount: quote, number: "refund")
    end
    assert_equal [ 100, -40, -60, -40 ], @user.point_entries.order(:id).pluck(:points)
    assert_equal(-40, @user.reload.points)
  end

  private

  def state
    [ @user.reload.points, @user.point_entries.count, Log.where(category: "points", target_id: @user.id).count ]
  end

  def post(actor, key, amount, revision, correction_id: nil)
    Points::Ledger.new(@user).adjust!(actor: actor, key: key, amount: amount.abs, revision: revision,
      remark: "测试竞争", correction_id: correction_id, direction: amount.positive? ? "manual_add" : "manual_sub").id
  rescue Points::Conflict
    :conflict
  end

  def race
    ready, start = Queue.new, Queue.new
    revision = Points::Book.read(@user).revision(Points::Settings.current)
    workers = 2.times.map do |i|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          yield i, revision
        end
      end
    end
    Timeout.timeout(10) do
      2.times { ready.pop }
      2.times { start << true }
      workers.map(&:value)
    end
  ensure
    start.close
    workers.each(&:join)
  end
end
