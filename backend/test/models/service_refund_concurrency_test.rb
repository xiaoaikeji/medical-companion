require "test_helper"
require "timeout"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_arrival"
require_relative "../support/appointment_refund"

class ServiceRefundConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include AppointmentSetup
  include AppointmentArrival
  include AppointmentRefund

  Flow = Appointments::ServiceRefund
  Review = Appointments::ServiceRefundReview

  setup do
    prepare_appointments
    arrival_setup
    @service.update!(price: 29800)
    @row = received(record(@a, "review", service_version: @service.lock_version, requested_taker_id: @taker.id))
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    travel_to @at
    confirmed(@row.reload)
    as_worker { verify(@row, read_code(@row)) }
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
  end

  teardown do
    accounts = [ @buyer, @other, @worker ].map(&:id)
    Log.where(target_type: "Order", target_id: @row.id).delete_all
    MarketingEvent.where(user_id: accounts).delete_all
    Order.where(user_id: accounts).delete_all
    Taker.where(id: @taker.id).delete_all
    Patient.where(user_id: accounts).delete_all
    UserApp.where(user_id: accounts).delete_all
    User.where(id: accounts).delete_all
    @apps.each(&:delete)
    [ @service, @category, @hospital, @area, @settings ].each(&:delete)
    Setting.where(key: "admin_user_access:#{@desk.id}").delete_all
    @desk.delete
  end

  test "a buyer replay and a reviewer serialize in either order" do
    [ true, false ].each do |buyer_first|
      ticket = quote(9000)
      number = submit(@a, ticket).fetch("refund_no")
      plan = Review.preview(@desk, @row.id, number: number)
      replay = -> { assert_equal number, submit(@a, ticket).fetch("refund_no") }
      review = -> { Review.decide!(@desk, @row.id, number: number, ticket: plan.ticket) }
      buyer_first ? race(replay, review) : race(review, replay)
    end
    assert_equal %w[approved approved], @row.reload.service_refunds.pluck("status")
    assert_equal 2, logs("appointment.service_approved")
    assert_balance(9000, 9000)
  end

  test "an application from another app and a new request via the payer invalidate the older review" do
    number = submit(@b, quote(9000)).fetch("refund_no")
    plan = Review.preview(@desk, @row.id, number: number)
    ticket = quote(9800)
    race(-> { submit(@a, ticket) }, -> {
      error = assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, number: number, ticket: plan.ticket) }
      assert_match(/已变化/, error.message)
    })
    assert_equal 0, logs("appointment.service_approved")
    assert_balance(9000, 9800)
  end

  test "two sessions on different bindings can submit the same ticket only once" do
    ticket = quote(9800)
    race(-> { submit(@b, ticket) }, -> { submit(@a, ticket) }, after: /FROM "users" .*FOR UPDATE/)
    assert_balance(9800)
  end

  test "a session revoked while waiting cannot authorize from the initial read" do
    ticket = quote(9000)
    binding = UserApp.for_app(@apps.last).find_by!(user: @buyer)
    race(-> { binding.with_lock { binding.update!(sessions: {}) } },
      -> { assert_raises(Patients::Denied) { submit(@b, ticket) } })
    assert_balance
  end

  private

  def quote(cents) = Flow.preview(@a, @row.id, requested_cents: cents).fetch("ticket")
  def submit(actor, ticket) = Flow.request!(actor, @row.id, ticket: ticket, reason: "核实实际服务")
  def logs(action) = Log.where(target_type: "Order", target_id: @row.id, action: action).count

  def assert_balance(*amounts)
    assert_equal amounts, @row.reload.service_refunds.pluck("amount_cents")
    balance = Appointments::RefundBalance.new(@row)
    assert_nil balance.reconcile(nil, allow_pending: true)
    assert_equal amounts.sum, balance.reserved
    assert_equal 29800 - amounts.sum, balance.available
    assert_equal amounts.size, logs("appointment.service_refund")
    assert_equal [ 29800, 0 ], [ @row.paid, @row.refunded ]
    assert_equal 1, MarketingEvent.where(number: @row.order_no, action: "settle").count
  end

  # Pause after the first actual lock, whichever table comes first. Release
  # as soon as PostgreSQL observes the other connection waiting for this one.
  def race(first, second, after: /FROM "(user_apps|users)" .*FOR (UPDATE|SHARE)/)
    owner = Thread.current
    db = ApplicationRecord.connection
    pid = db.select_value("SELECT pg_backend_pid()")
    ready = Queue.new
    job = nil
    observe = lambda do |*args|
      next unless Thread.current == owner && !job && args.last[:sql].match?(after)
      job = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          ready << connection.select_value("SELECT pg_backend_pid()")
          second.call
        end
      end
      Timeout.timeout(8) do
        waiter = ready.pop
        ApplicationRecord.uncached do
          until db.select_value("SELECT #{pid} = ANY(pg_blocking_pids(#{waiter}))")
            flunk("second transaction finished without waiting") unless job.alive?
            sleep 0.01
          end
        end
      end
    end
    ActiveSupport::Notifications.subscribed(observe, "sql.active_record") { first.call }
    assert job, "first transaction took no observed lock"
    job.value
  ensure
    job&.join(8)
  end
end
