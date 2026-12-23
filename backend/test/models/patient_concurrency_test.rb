require "test_helper"
require "timeout"

class PatientConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @user = User.create!(platform: "wechat", nickname: "同一用户")
    @apps = Array.new(2) { App.create!(provider: "wechat", status: "active", appid: SecureRandom.hex(6)) }
    @one, @two = @apps.map do |app|
      identity = UserApp.create!(app: app, user: @user, openid: SecureRandom.hex)
      Patients::Registry.new(Patients::Session.new(app: app, token: MiniProgramSession.issue!(identity)[:token]))
    end
  end

  teardown do
    Log.where(category: "patients", actor_type: "User", actor_id: @user.id).delete_all
    Patient.where(user: @user).delete_all
    UserApp.where(user: @user).delete_all
    User.where(id: @user.id).delete_all
    App.where(id: @apps.map(&:id)).delete_all
    Setting.where(id: @limit.id).delete_all if @limit
  end

  test "a restore cannot claim the last slot already taken by another app" do
    @limit = Setting.create!(key: "booking", settings: { patient_limit: 1 })
    old = Patient.create!(user: @user, name: "叶子", deleted_at: Time.current)
    race(-> { @one.create!({ name: "新建" }) }) do
      assert_raises(Patients::Conflict) { @two.restore!(old.id, version: 0, reason: "needed") }
    end
    assert old.reload.deleted_at
    assert_equal 1, @two.list.length
  end

  test "a new profile cannot race a restoration with the same normalized id number" do
    old = Patient.create!(user: @user, name: "叶子", deleted_at: Time.current, id_number: "TEST-234X")
    race(-> { @one.restore!(old.id, version: 0, reason: "needed") }) do
      assert_raises(Patients::Conflict) { @two.create!({ name: "新建", id_number: " TEST-234x " }) }
    end
    assert_equal [ old.id ], @two.list.pluck(:id)
  end

  test "a concurrent edit rechecks identity uniqueness and a stale self switch asks again" do
    other = @one.create!({ name: "母亲" })
    race(-> { @one.create!({ name: "小叶", id_number: "TEST-123X", relationship: "本人" }) }) do
      assert_raises(Patients::Conflict) { @two.update!(other[:id], version: 0, values: { id_number: "TEST-123x" }) }
      assert_raises(Patients::Registry::Confirmation) do
        @two.update!(other[:id], version: 0, values: { relationship: "本人" })
      end
    end
    assert_nil Patient.find(other[:id]).id_number
    assert_equal 1, Patient.active.where(user: @user, relationship: "本人").count
  end

  private

  def race(first, &second)
    ready = Queue.new
    owner = ApplicationRecord.connection.select_value("SELECT pg_backend_pid()")
    job = nil
    ApplicationRecord.transaction do
      first.call
      job = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          ready << connection.select_value("SELECT pg_backend_pid()")
          second.call
        end
      end
      Timeout.timeout(10) do
        waiter = ready.pop
        ApplicationRecord.uncached do
          until ApplicationRecord.connection.select_value("SELECT #{owner} = ANY(pg_blocking_pids(#{waiter}))")
            flunk("worker did not wait: #{job.value.inspect}") unless job.alive?
            sleep 0.01
          end
        end
      end
    end
    job.value
  ensure
    job&.join(10)
  end
end
