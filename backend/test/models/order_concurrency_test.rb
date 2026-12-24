require "test_helper"
require "timeout"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

class OrderConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include AppointmentSetup
  include AppointmentBenefits

  setup { prepare_appointments }

  teardown do
    accounts = [ @buyer, @other, @worker ].map(&:id)
    Log.where(category: "appointment", actor_type: "User", actor_id: accounts).delete_all
    MarketingEvent.where(user_id: accounts).delete_all
    offers = Coupon.where(user_id: accounts).pluck(:marketing_offer_id) + PassPurchase.where(user_id: accounts).pluck(:marketing_offer_id)
    Coupon.where(user_id: accounts).delete_all
    PassEntry.where(user_id: accounts).delete_all
    PassCard.where(holder_id: accounts).delete_all
    PassPurchase.where(user_id: accounts).delete_all
    MarketingOffer.where(id: offers).delete_all
    PointEntry.where(user_id: accounts).delete_all
    PointOperation.where(user_id: accounts).delete_all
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

  test "two agents wait on the same original request, exactly one version can win" do
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 20))
    admins = %w[desk_a desk_b].map { |name| create_authorized_admin!(username: name, role: "customer_service") }
    row = record(@a, "desk", at: @at + 3.hours, accept_coordination: true)
    workflow = Appointments::Coordination
    tickets = admins.map { |actor| workflow.options(actor, row.id, version: 0, at: @at).first.ticket }
    race(-> { workflow.propose!(admins.first, row.id, version: 0, ticket: tickets.first) }) do
      assert_raises(workflow::Stale) { workflow.propose!(admins.last, row.id, version: 0, ticket: tickets.last) }
    end
    assert_equal [ admins.first.id ], Log.where(action: "appointment.proposed", target_id: row.id).pluck(:actor_id)
    assert_equal 1, row.reload.lock_version
  ensure
    Array(admins).each do |actor|
      Log.where(category: "appointment", actor_type: "Admin", actor_id: actor.id).delete_all
      Setting.where(key: "admin_user_access:#{actor.id}").delete_all
      actor.delete
    end
  end

  test "two different buyers and apps compete for the same worker and the second sees the committed window" do
    first = Appointments::Intake.new(@b)
    second = Appointments::Intake.new(@c)
    a = { key: "one", values: @values.merge(requested_taker_id: @taker.id) }
    b = { key: "two", values: a[:values].merge(patient_id: @foreign.id) }
    a[:ticket] = first.preview(**a).ticket
    b[:ticket] = second.preview(**b).ticket
    race(-> { first.record!(**a) }) do
      assert_raises(Appointments::Matching::Conflict) { second.record!(**b) }
    end
    assert_equal 1, Appointments::Calendar.for(taker_ids: [ @taker.id ]).count
  end

  test "the last card unit cannot be held twice for two family members across apps" do
    card = pass_card
    compete(choice: "card", bucket: "office", card_id: card.id)
    assert_equal 1, card.pass_entries.where(state: "held").count
  end

  test "one coupon across two apps can only be held by one order" do
    coupon = voucher
    compete(choice: "coupon", coupon_id: coupon.id)
    assert_equal Order.find_by!(user_id: @buyer.id).order_no, coupon.reload.order_number
  end

  test "a signed point allocation across apps cannot be spent twice" do
    grant_points(1000)
    compete(use_points: true)
    assert_equal 1000, Points::Book.read(@buyer).held
  end

  private

  def compete(**choice)
    a = { key: "one", values: @values }
    b = { key: "two", values: @values.merge(patient_id: @same.id) }
    first, second = [ @a, @b ].map { |session| Appointments::Intake.new(session) }
    a[:ticket] = first.preview(**a, **choice).ticket
    b[:ticket] = second.preview(**b, **choice).ticket
    race(-> { first.record!(**a) }) do
      assert_raises(Marketing::Error) { second.record!(**b) }
    end
    assert_equal 1, Order.where(user_id: @buyer.id).count
  end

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
