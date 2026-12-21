require "test_helper"
require "timeout"

class MembershipConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @user = User.create!(platform: "wechat")
  end

  teardown do
    MembershipEvent.where(user: @user).delete_all
    MembershipRecord.where(user: @user).delete_all
    @user.destroy!
    Setting.where(key: "membership", settings: {}).delete_all
  end

  test "two deliveries and two refund callbacks each commit one fact" do
    race { |a| a.complete!(number: "H1", kind: "service", cents: 5000) }
    assert_equal 1, MembershipRecord.where(user: @user).count
    assert_equal 1, Memberships::Account.read(@user).progress["count"]
    Memberships::Account.write(@user) { |a| a.request_refund!(original: "H1", number: "R", cents: 5000) }
    race { |a| a.resolve_refund!(number: "R", outcome: "success", cents: 5000) }
    assert_equal 0, Memberships::Account.read(@user).progress["count"]
    assert_equal 3, MembershipEvent.where(user: @user).count
  end

  private

  def race(&block)
    ready = Queue.new
    start = Queue.new
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          Memberships::Account.write(@user, &block)
        end
      end
    end
    Timeout.timeout(10) do
      2.times { ready.pop }
      2.times { start << true }
      assert_equal 1, workers.map { |worker| worker.value.id }.uniq.size
    end
  ensure
    start.close
    workers.each(&:join)
  end
end
