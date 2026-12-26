require "test_helper"
require "sidekiq/testing"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"

class AppointmentBookingReminderTest < ActiveSupport::TestCase
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival

  Reminder = Appointments::BookingReminder
  Change = Appointments::Change

  setup do
    prepare_appointments
    arrival_setup
    @admin = create_authorized_admin!(username: "reminder_manager")
    @rules = Setting.create!(key: "notifications", settings: {})
  end

  test "no default opening and no retroactive reminder for an older confirmation" do
    order = booked
    assert_equal "scheduled", order.status
    assert_empty Reminder.snapshot(order)
    older = Log.find_by!(action: "appointment.ready", target_id: order.id)
    publish(true)
    travel_to @at - 1.hour
    assert_no_difference([ "Log.count", "Notification.count" ]) { Reminder.publish(older.id, 60) }
    assert_empty Reminder.snapshot(order)
  end

  test "an afternoon confirmation for 09:00 tomorrow skips the missed daily node" do
    travel_to @at - 18.hours
    publish(true)
    order = booked
    fields = Reminder.snapshot(order)
    assert_equal [ 60 ], fields.dig("booking_reminder", "minutes")
    source = confirmation(order)
    assert_no_difference("Log.count") { Reminder.publish(source.id, 60) }
    travel_to @at - 1.hour
    assert_no_difference("Log.count") { Reminder.publish(source.id, 1440) }
    assert_difference("Log.where(action: Reminder::EVENT).count", 1) { 2.times { Reminder.publish(source.id, 60) } }
    event = Log.find_by!(action: Reminder::EVENT)
    assert Reminder.current?(order.reload, event)
    assert_empty Notification.all
    assert_equal 1, Log.where(action: "notification.order_skipped", target_id: order.id).count
    travel_to @at
    refute Reminder.current?(order.reload, event)
  end

  test "published offsets are frozen per arrangement and switching back does not reactivate old nodes" do
    publish(true, [ 90, 30 ])
    order = booked
    fields = Reminder.snapshot(order)
    assert_equal [ 90, 30 ], fields.dig("booking_reminder", "minutes")
    source = confirmation(order)
    change_leads([ 60 ])
    travel_to @at - 90.minutes
    Reminder.publish(source.id, 90)
    event = Log.find_by!(action: Reminder::EVENT)
    assert Reminder.current?(order.reload, event)
    publish(false)
    publish(true)
    refute Reminder.current?(order.reload, event)
    travel_to @at - 30.minutes
    assert_no_difference("Log.count") { Reminder.publish(source.id, 30) }
  end

  test "retaining the same worker on a changed date invalidates the old time" do
    publish(true)
    order = booked
    source = confirmation(order)
    at = @at + 1.day
    Change.request!(@b, order.id, version: order.lock_version, kind: "reschedule", at: at)
    option = Change.options(@desk, order.id, version: order.reload.lock_version, at: at).sole
    Change.propose!(@desk, order.id, version: order.lock_version, ticket: option.ticket)
    offer = Change.receive!(@a, order.id, version: order.reload.lock_version)
    Change.respond!(@b, order.id, version: offer[:version], decision: :agree)
    assert_equal @taker.id, order.reload.taker_id
    fields = Reminder.snapshot(order)
    assert_equal at.iso8601(6), fields.dig("booking_reminder", "start_at")
    assert_equal [ 1440, 60 ], fields.dig("booking_reminder", "minutes")
    travel_to @at - 1.hour
    assert_no_difference("Log.count") { Reminder.publish(source.id, 60) }
  end

  test "an unaccepted, cancelled or unverified appointment is never promoted to a confirmed slot" do
    publish(true)
    order = booked(accept: false)
    assert_empty Reminder.snapshot(order)
    as_worker { Appointments::Dispatch.respond!(@session, id: order.id, **current(order), answer: :accept) }
    source = confirmation(order.reload)
    Appointments::Cancellation.request!(@a, order.id, version: order.lock_version, reason: "unneeded")
    assert_empty Reminder.snapshot(order.reload)
    travel_to @at - 1.hour
    assert_no_difference("Log.count") { Reminder.publish(source.id, 60) }
  end

  private

  def publish(enabled, leads = nil)
    apply_setting(Reminder::SWITCH, enabled ? "1" : "0")
    change_leads(leads) if leads
  end

  def change_leads(leads) = apply_setting(Reminder::LEADS, leads.join(","))

  def apply_setting(kind, value)
    revision = Directory::Change.revision(kind, @rules.reload, @settings)
    Directory::Change.new(actor: @admin, revision: revision).setting(kind, value)
  end

  def confirmation(order)
    Log.where(target_type: "Order", target_id: order.id, category: "appointment", action: "appointment.ready").sole
  end
end
