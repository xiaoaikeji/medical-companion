require "test_helper"
require_relative "../support/appointment_setup"

class AppointmentCoordinationNoticeTest < ActiveSupport::TestCase
  include AppointmentSetup
  Flow = Appointments::Coordination
  Notice = Appointments::CoordinationNotice

  setup do
    prepare_appointments
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 45))
    @desk = create_authorized_admin!(username: "notice_coordinator", role: "customer_service")
    @row = record(@a, "unpaid", at: @at + 4.hours, accept_coordination: true)
    @event = propose(@at)
  end

  test "checking the current proposal never reserves staff or starts the buyer clock" do
    before = [ @row.attributes, Log.count, Notification.count ]
    locks = []
    hook = ->(*args) { locks << args.last[:sql] if args.last[:sql].match?(/FOR (?:NO KEY )?(?:UPDATE|SHARE)|pg_.*lock/i) }
    ActiveSupport::Notifications.subscribed(hook, "sql.active_record") { 2.times { assert Notice.current?(@row, @event) } }
    assert_empty locks
    assert_nil Flow.deadline(@row)
    assert_nil @row.taker_id
    assert_equal before, [ @row.reload.attributes, Log.count, Notification.count ]
    offer = Flow.receive!(@b, @row.id, version: @row.lock_version)
    assert_in_delta 45.minutes, offer.reply_due_at - Time.current, 2
    refute Notice.current?(@row.reload, @event)
  end

  test "changed, superseded, closed and expired offers are not reminders" do
    fresh = propose(@at + 1.hour)
    refute Notice.current?(@row, @event)
    assert Notice.current?(@row, fresh)
    travel_to(@at + 1.hour) { refute Notice.current?(@row, fresh) }
    Flow.unable!(@desk, @row.id, version: @row.lock_version)
    refute Notice.current?(@row.reload, fresh)
  end

  test "an unavailable candidate or a changed response limit invalidates the offer" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 15))
    refute Notice.current?(@row, @event)
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 45))
    assert Notice.current?(@row, @event)
    @taker.update!(profile: @taker.profile.merge("schedule" => {}))
    refute Notice.current?(@row, @event)
  end

  private

  def propose(at)
    choice = Flow.options(@desk, @row.id, version: @row.lock_version, at: at).first
    @row = Flow.propose!(@desk, @row.id, version: @row.lock_version, ticket: choice.ticket)
    Log.where(target_type: "Order", target_id: @row.id, action: Notice::EVENT).order(:id).last
  end
end
