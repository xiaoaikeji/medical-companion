require "test_helper"
require "timeout"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class LeaveWithdrawalConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include Devise::Test::IntegrationHelpers

  setup do
    prepare_appointments
    @desk, @second = %w[leave_staff order_staff].map do |name|
      create_authorized_admin!(username: name, role: "customer_service")
    end
    @session = appointment_session(@apps.first, @worker)
    @card = pass_card
  end

  teardown do
    users = [ @buyer, @other, @worker ].map(&:id)
    Log.where(target_type: "Order", target_id: @row.id).delete_all
    Log.where(target_type: "Taker", target_id: @taker.id).delete_all
    MarketingEvent.where(user_id: users).delete_all
    offer = @card.pass_purchase.marketing_offer_id
    PassEntry.where(user_id: users).delete_all
    PassCard.where(holder_id: users).delete_all
    PassPurchase.where(user_id: users).delete_all
    MarketingOffer.where(id: offer).delete_all
    Order.where(user_id: users).delete_all
    Taker.where(id: @taker.id).delete_all
    Patient.where(user_id: users).delete_all
    UserApp.where(user_id: users).delete_all
    User.where(id: users).delete_all
    @apps.each(&:delete)
    [ @service, @category, @hospital, @area, @settings ].each(&:delete)
    [ @desk, @second ].each do |actor|
      Setting.where(key: "admin_user_access:#{actor.id}").delete_all
      actor.delete
    end
  end

  test "the leave desk and order desk withdraw one invitation once" do
    invite_and_file
    version = leave["version"]
    first = -> {
      Appointments::Leave.review!(@desk, person_id: @taker.id, no: @number, version: version,
        order_id: @row.id, order_version: @round[:version], operation: "withdraw", note: "已核实")
    }
    second = -> { Appointments::Dispatch.withdraw!(@second, @row.id, **@round) }
    error = compete(first, second)
    assert_instance_of Catalog::Error, error
    assert_match(/订单已变化/, error.message)
    assert_equal "withdraw", leave["items"].sole["result"]
    assert_nil @row.reload.taker_id
    assert_equal "held", PassEntry.find_by!(user_id: @buyer.id).state
    assert_equal 1, Log.where(target_type: "Order", target_id: @row.id, action: "appointment.withdrawn").count
    assert_equal 1, Log.where(target_type: "Taker", target_id: @taker.id, action: "taker.leave_item").count
  end

  { "approve" => "reject", "reject" => "approve", "handover" => "handover" }.each do |operation, other|
    test "leave #{operation} serializes with the order desk's #{other}" do
      @service.update!(rules: @service.rules.merge("required_documents" => [])) if operation == "handover"
      @row = booked(card: @card)
      if operation == "handover"
        travel_to @at
        confirmed(@row)
        as_worker { verify(@row, read_code(@row)) }
      else
        as_worker { Appointments::Change.exit!(@session, @row.id, **current(@row), reason: "本人临时有事") }
      end
      order_version = @row.reload.lock_version
      file_leave
      version = leave["version"]
      first = -> {
        Appointments::Leave.review!(@desk, person_id: @taker.id, no: @number, version: version,
          order_id: @row.id, order_version: order_version, operation: operation, note: "请假页核实")
      }
      second = -> { Appointments::Change.resolve!(@second, @row.id, version: order_version, operation: other, note: "原单核实") }
      error = compete(first, second)
      assert_instance_of Catalog::Error, error
      assert_match(/重新核对/, error.message)
      assert_equal operation, leave["items"].sole["result"]
      field = operation == "handover" ? "handover" : "exit"
      assert_equal "请假页核实", @row.reload.assignment.dig(field, "opinion")
      assert_equal 1, Log.where(target_type: "Order", target_id: @row.id,
        action: %w[appointment.exit_approved appointment.exit_rejected appointment.handover]).count
      assert_equal (operation == "handover" ? "confirmed" : "held"), @card.pass_entries.sole.state
    end
  end

  test "an aborted desk transaction asks for a fresh check without replaying the action" do
    invite_and_file
    sign_in @second
    attempts = 0
    interrupt = lambda do |log|
      if log.action == "appointment.withdrawn"
        attempts += 1
        raise ActiveRecord::Deadlocked
      end
    end
    Log.set_callback(:create, :before, interrupt)
    post invitation_admins_order_path(@row), params: @round.merge(operation: "withdraw")
    assert_response :see_other
    assert_match(/核对最新邀请/, flash[:alert])
    assert_equal 1, attempts
    assert @row.reload.invited?(@round[:attempt])
    assert_nil leave["items"].sole["result"]
  ensure
    Log.skip_callback(:create, :before, interrupt)
  end

  private

  def invite_and_file
    intake = Appointments::Intake.new(@a)
    args = { key: "leave", values: @values.merge(requested_taker_id: @taker.id) }
    ticket = intake.preview(**args, choice: "card", card_id: @card.id, bucket: "office").ticket
    @row = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@a).cover!(@row.id, ticket: ticket)
    Appointments::Dispatch.direct!(@row.id)
    @round = { version: @row.reload.lock_version, attempt: @row.assignment.fetch("attempt_no"), reason: "verify" }
    file_leave
  end

  def file_leave
    @number = as_worker { Appointments::Leave.file!(@session, key: "absence", start_at: @at, end_at: @at + 1.hour, reason: "临时有事") }
  end

  def leave = @taker.reload.schedule.fetch("leaves").sole

  # Release the first transaction as soon as PostgreSQL observes its waiter.
  # Do not assume which table is acquired first, or take a synthetic lock.
  def compete(first, second)
    owner = Thread.current
    db = ApplicationRecord.connection
    pid = db.select_value("SELECT pg_backend_pid()")
    ready = Queue.new
    job = nil
    observe = lambda do |*args|
      next unless Thread.current == owner && !job && args.last[:sql].match?(/FROM "(users|patients|orders|takers)" .*FOR UPDATE/)
      job = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          ready << connection.select_value("SELECT pg_backend_pid()")
          second.call
        rescue Catalog::Error => error
          error
        end
      end
      Timeout.timeout(5) do
        waiter = ready.pop
        ApplicationRecord.uncached do
          until db.select_value("SELECT #{pid} = ANY(pg_blocking_pids(#{waiter}))")
            flunk("expected the other desk to wait") unless job.alive?
            sleep 0.01
          end
        end
      end
    end
    ActiveSupport::Notifications.subscribed(observe, "sql.active_record") { first.call }
    assert job, "first transaction took no observed lock"
    job.value
  ensure
    job&.join(6)
  end
end
