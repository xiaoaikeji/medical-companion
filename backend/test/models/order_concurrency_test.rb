require "test_helper"
require "timeout"
require_relative "../support/appointment_setup"

class OrderConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include AppointmentSetup

  setup { prepare_appointments }

  teardown do
    accounts = [ @buyer, @other, @worker ].map(&:id)
    Log.where(category: "appointment", actor_type: "User", actor_id: accounts).delete_all
    Order.where(user_id: accounts).delete_all
    Taker.where(id: @taker.id).delete_all
    Patient.where(user_id: accounts).delete_all
    UserApp.where(user_id: accounts).delete_all
    User.where(id: accounts).delete_all
    App.where(id: @apps.map(&:id)).delete_all
    Service.where(id: @service.id).delete_all
    Category.where(id: @category.id).delete_all
    Hospital.where(id: @hospital.id).delete_all
    Area.where(id: @area.id).delete_all
    @settings.delete
  end

  test "two sessions submitting the same key wait for one committed order and one log" do
    original = nil
    race(-> { original = record }) { assert_equal original.id, record(@b).id }
    assert_equal [ @apps.first.id ], Order.where(user_id: @buyer.id).pluck(:app_id)
    assert_equal 1, Log.where(target_type: "Order", target_id: original.id, action: "appointment.record").count
  end

  test "a waiting removal rechecks the open order after the buyer lock" do
    race(-> { record }) do
      registry = Patients::Registry.new(@b)
      assert_raises(Patients::Conflict) { registry.archive!(@patient.id, version: 0, reason: "unused") }
    end
    assert_nil @patient.reload.deleted_at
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
