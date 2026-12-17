require "test_helper"
require "timeout"
require_relative "../support/peizhen_references"

class PeizhenReferenceConcurrencyTest < ActiveSupport::TestCase
  include PeizhenReferences
  self.use_transactional_tests = false

  teardown do
    Reference.delete_all
    if @source
      @sharing.destroy!
      App.where(open_platform_account: @platform).update_all(open_platform_account_id: nil)
      @platform.destroy!
      @platform.operator.destroy!
      merge_log.delete_all
      UserApp.where(user_id: [ @source.id, @target.id ]).delete_all
      User.where(id: [ @source.id, @target.id ]).delete_all
      App.where(id: [ @official.id, @mini.id ]).delete_all
    end
    App.where(id: @empty.id).delete_all if @empty
  end

  test "R04 reference first blocks app deletion" do
    empty_app
    blocked_race(-> { reference(@empty) }, -> { App.find(@empty.id).destroy })
    assert App.exists?(@empty.id)
    assert_equal @empty.id, Reference.sole.app_id
    trace("app retained, references=1")
  end

  test "R04 deletion first blocks app reference even if the writer skips the lock" do
    empty_app
    blocked_race(-> { @empty.destroy! }, -> { assert_raises(ActiveRecord::RecordNotFound) { reference(@empty) } })
    assert_raises(ActiveRecord::InvalidForeignKey) { Reference.create!(app_id: @empty.id) }
    assert_not App.exists?(@empty.id)
    assert_empty Reference.all
    trace("app removed, references=0, FK rejected")
  end

  test "R04 reference first blocks fan merge after successful preflight" do
    build_pair
    assert Wechat::FanUserMerger.pure_fan_user?(@source, allowed_appids: @apps)
    blocked_race(-> { reference(@source) }, -> { merge_source })
    assert User.exists?(@source.id)
    assert_equal @source.id, Reference.sole.user_id
    assert_equal @source.id, @binding.reload.user_id
    assert_empty merge_log
    trace("source retained, references=1, owner=source, merge successes=0")
  end

  test "R04 merge first blocks late reference and moves the binding only once" do
    build_pair
    blocked_race(-> { merge_source }, -> { assert_raises(ActiveRecord::RecordNotFound) { reference(@source) } })
    assert_raises(ActiveRecord::InvalidForeignKey) { Reference.create!(user_id: @source.id) }
    assert_empty Reference.all
    assert_not User.exists?(@source.id)
    assert_equal @target.id, @binding.reload.user_id
    assert_nil merge_source
    assert_equal 1, merge_log.count
    trace("source removed, references=0, FK rejected, owner=target, merge successes=1")
  end

  private

  def empty_app
    @empty = App.create!(provider: "wechat", appid: "empty-#{SecureRandom.hex(6)}")
  end

  def reference(parent)
    Reference.transaction do
      parent.class.lock.find(parent.id)
      Reference.create!(parent.is_a?(App) ? { app_id: parent.id } : { user_id: parent.id })
    end
  end

  # Keep the first transaction open until PostgreSQL itself reports that the
  # second backend is waiting for it. Scheduling delays cannot fake a race.
  def blocked_race(first, second)
    connection = ApplicationRecord.connection
    @blocker = connection.select_value("SELECT pg_backend_pid()")
    ready = Queue.new
    worker = nil
    ApplicationRecord.transaction do
      first.call
      worker = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |other|
          ready << other.select_value("SELECT pg_backend_pid()")
          second.call
        end
      end
      Timeout.timeout(10) do
        @waiter = ready.pop
        assert_not_equal @blocker, @waiter
        ApplicationRecord.uncached do
          until connection.select_value("SELECT #{@blocker} = ANY(pg_blocking_pids(#{@waiter}))")
            flunk("contender did not block: #{worker.value.inspect}") unless worker.alive?
            sleep 0.01
          end
        end
      end
    end
    worker.value
  ensure
    worker&.join(10)
  end

  def trace(result)
    puts "#{name}: pg_blocking_pids(#{@waiter}) includes #{@blocker} -> #{result}" if ENV["PEIZHEN_R04_TRACE"]
  end
end
