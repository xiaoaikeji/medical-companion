require "test_helper"
require_relative "../support/appointment_setup"

class AppointmentIntakeTest < ActiveSupport::TestCase
  include AppointmentSetup

  setup { prepare_appointments }

  test "verified identity origin, retry, isolation, snapshots and opaque logging" do
    one = record
    assert_match(/\A[0-9]{12}\z/, one.order_no)
    assert_equal one.created_at.in_time_zone("Asia/Shanghai").strftime("%y%m%d"), one.order_no.first(6)
    assert_equal one, record(@b)
    assert_equal @apps.first.id, one.app_id
    assert_equal @apps.first.appid, one.source["appid"]
    assert_equal @apps.last.id, record(@b, "request2", patient_id: @same.id).app_id
    assert_equal @other.id, record(@c, "request1", patient_id: @foreign.id).user_id
    assert_equal 3, Order.distinct.count(:order_no)
    assert_raises(Appointments::Intake::Invalid) { record(@a, "request1", patient_id: @same.id) }
    assert_raises(Patients::Denied) { record(@c, "wrong") }
    assert_equal "pending_payment", one.status
    assert_equal "unpaid", one.payment_status
    assert_equal 18800, one.amount_due
    assert_nil one.taker_id
    assert_empty one.details["assignment"]
    assert_equal "郑小秋", one.details.dig("contact", "name")
    assert_equal "13000008887", @patient.reload.phone
    @service.update!(price: 19500, name: "陪检", duration: 90)
    @hospital.update!(name: "青松医院西院区")
    @patient.update!(name: "王晨")
    @apps.first.update!(nickname: "新名称")
    one.reload
    assert_equal [ "陪同问诊", 18800, 60, "platform" ], one.item.values_at("name", "price", "duration", "price_source")
    assert_equal "王明华", one.snapshot.dig("patient", "name")
    assert_equal "青松医院东院区", one.location["hospital"]
    assert_equal "榕城陪诊", one.source["name"]
    assert_raises(Appointments::Intake::Invalid) { record(@a, "stale") }
    assert_equal one, record
    refute_match(/SPECIMEN|TEST-ONLY|13000008887|id_number|insurance_number/, [ one.details, one.snapshot ].to_s)
    refute_match(/王明华|郑小秋|13000005555|SPECIMEN|TEST-ONLY/, [ one.inspect, one.as_json, Log.pluck(:details) ].to_s)
    assert_equal 3, Log.where(action: "appointment.record").count
    assert_equal one.order_no, Log.find_by!(action: "appointment.record", target_id: one.id).details["order_no"]
    @apps.first.update!(status: "disabled")
    assert_raises(Patients::Denied) { record }
  end

  test "business numbers use the Beijing creation day and six digits even at midnight" do
    original = SecureRandom.method(:random_number)
    SecureRandom.define_singleton_method(:random_number) { |limit| limit == 1_000_000 ? 42 : original.call(limit) }
    assert_equal "261222000042", BusinessNumber.generate(Time.utc(2026, 12, 22, 15, 59, 59))
    assert_equal "261223000042", BusinessNumber.generate(Time.utc(2026, 12, 22, 16))
    %w[PZ32E9436F820865B99A 20261223103045000042 26122300004].each do |value|
      invalid = Order.new(order_no: value)
      invalid.valid?
      assert invalid.errors[:order_no].any?
    end
  ensure
    SecureRandom.define_singleton_method(:random_number, original)
  end

  test "a number collision retries only the insert and repeated collisions leave no partial order" do
    original = BusinessNumber.method(:generate)
    first = record
    alternate = first.order_no.first(6) + (first.order_no.last(6) == "000042" ? "000043" : "000042")
    numbers = [ first.order_no, alternate ]
    BusinessNumber.define_singleton_method(:generate) { |_| numbers.shift || first.order_no }
    second = record(@b, "retry", at: @at + 1.hour)
    assert_equal alternate, second.order_no
    assert_equal second, record(@a, "retry", at: @at + 1.hour)
    assert_raises(ActiveRecord::RecordNotUnique) { record(@b, "blocked", at: @at - 1.hour) }
    assert_equal 2, Order.count
    assert_equal [ first.order_no, alternate ], Log.where(action: "appointment.record").order(:id).map { |log| log.details["order_no"] }
  ensure
    BusinessNumber.define_singleton_method(:generate, original)
  end

  test "the original source and ordinary contact cannot be rewritten by material updates" do
    row = record
    other = @apps.last
    assert_not row.update(details: row.details.merge("source" => Order.origin_for(other)))
    row.reload
    assert_not row.update(details: row.details.merge("contact" => { "name" => "替换", "phone" => "12345" }))
    assert_equal "郑小秋", row.reload.details.dig("contact", "name")
    forged = row.dup
    forged.assign_attributes(user: @other, patient: @foreign, app: other, details: row.details.merge("source" => Order.origin_for(other)))
    assert_not forged.valid?
    assert_includes forged.errors[:base], "请核对订单来源"
    @apps.first.update!(nickname: "新名称", status: "disabled")
    assert row.update(details: row.details.merge("materials" => { "authorized_documents" => [] }))
    assert_equal "榕城陪诊", row.reload.source.fetch("name")
  end

  test "the caller cannot invent terms, status, origin, assignee, protected data or a session" do
    assert_raises(Patients::Denied) { Appointments::Intake.new(@buyer) }
    assert_raises(ArgumentError) { Appointments::Intake.new(@a, source: []) }
    %i[user_id source app_id paid payable status order_no appointment_no taker_id snapshot proof materials].each do |key|
      assert_raises(Appointments::Intake::Invalid) { record(**{ key => 1 }) }
    end
    [ nil, { name: "王", phone: "" }, @values[:contact].merge(id_number: "FAKE"), @values[:contact].merge(name: "SPECIMEN-X234") ].each do |contact|
      assert_raises(Appointments::Intake::Invalid) { record(contact: contact) }
    end
    @patient.update!(deleted_at: Time.current)
    assert_raises(Patients::Denied) { record }
    assert_empty Order.all
  end

  test "actual buyer excluded, preview unchanged, appointment checks real campus and supplied commitments" do
    @taker.update!(user: @buyer)
    slot = TakerAvailability.for_day(service: @service, taker: @taker, date: @at.to_date, hospital_id: @hospital.id)
    assert slot.ranges.any?
    assert_match(/无人可接/, assert_raises(Appointments::Intake::Invalid) { record }.message)
    assert_raises(Appointments::Intake::Invalid) { record(requested_taker_id: @taker.id) }
    @taker.update!(user: @worker)
    assert_raises(Catalog::Error) { record(area_id: @area.id + 999) }
    occupied = record(@c, "busy", patient_id: @foreign.id)
    occupied.update!(taker: @taker, details: occupied.details.merge("assignment" => { "status" => "accepted" }))
    assert_raises(Catalog::Error) { record(requested_taker_id: @taker.id) }
    occupied.update!(status: "cancelled", payment_status: "closed")
    order = record(requested_taker_id: @taker.id)
    assert_nil order.taker_id
    assert_equal @taker.id, order.details.dig("assignment", "requested_taker_id")
    assert_equal "held", order.details.dig("assignment", "hold", "status")
    assert_raises(Catalog::Error) { record(@a, "late", at: @at + 2.hours, requested_taker_id: @taker.id) }
  end

  test "coordination needs affirmative choice, zero placeholder is neither priced nor paid" do
    @taker.update!(status: 4)
    assert_raises(Appointments::Intake::Invalid) { record }
    row = record(accept_coordination: true)
    assert_equal [ "coordinating", "unpaid", 0 ], [ row.status, row.payment_status, row.paid ]
    assert_nil row.amount_due
    assert_equal @service.price, row.item["price"]
    assert_raises(ActiveRecord::StatementInvalid) do
      Order.transaction(requires_new: true) { row.update_columns(payment_status: "covered") }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      Order.transaction(requires_new: true) { row.reload.update_columns(patient_id: @foreign.id) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      Order.transaction(requires_new: true) { row.reload.update_columns(details: row.details.merge("nested" => { "id_number" => "FAKE" })) }
    end
    require Rails.root.join("db/migrate/20261223080100_create_orders")
    assert_raises(ActiveRecord::IrreversibleMigration) { CreateOrders.new.down }
    assert_not row.reload.destroy
  end

  test "active bookings protect the campus and service, cancellation keeps the snapshot" do
    order = record
    assert_match(/未完成预约/, @hospital.business_reference_reason)
    actor = create_authorized_admin!(username: "catalog_orders", role: "operator")
    change = ServiceChange.new(@service, actor, { state: "selling", duration: "90", lock_version: @service.lock_version.to_s })
    assert_match(/未完成预约/, assert_raises(Catalog::Error) { change.save! }.message)
    order.update!(status: "cancelled", payment_status: "closed")
    assert_nil @hospital.business_reference_reason
    assert_equal "青松医院东院区", order.reload.location["hospital"]
  end

  test "audit failure rolls back the record and retry can succeed" do
    fail_audit = ->(log) { raise "failure" if log.action == "appointment.record" }
    begin
      Log.set_callback(:create, :before, fail_audit)
      error = assert_raises(RuntimeError) { record }
      assert_equal "failure", error.message
    ensure
      Log.skip_callback(:create, :before, fail_audit)
    end
    assert_empty Order.all
    assert_difference("Order.count") { record }
  end

  test "real open orders block deletion, missing patient-bound plan facts never become approval" do
    row = record
    registry = Patients::Registry.new(@a)
    attempt = -> { registry.archive!(@patient.id, version: 0, reason: "unused") }
    assert_match(/未完成订单/, assert_raises(Patients::Conflict) { attempt.call }.message)
    assert_raises(Patients::Denied) { Patients::OrderAccess.new(@a).review(row.id) }
    row.update!(status: "cancelled", payment_status: "closed")
    assert_raises(Patients::Denied) { attempt.call }
    @patient.update!(deleted_at: Time.current)
    assert_equal @patient.id, row.reload.patient_id
    assert_equal "王明华", row.snapshot.dig("patient", "name")
  end

  test "persisted material revocation locks all open orders, excludes historical and refuses stale changes" do
    items = [ record, record(@b, "another", at: @at + 1.hour), record(@a, "previous", at: @at - 1.hour) ]
    items.last.update!(status: "completed", payment_status: "paid", paid: 18800, paid_at: Time.current, completed_at: Time.current)
    data = { "required_documents" => [ 1, 2 ], "authorized_documents" => [ 1, 2 ], "revisions" => { "1" => 1, "2" => 1 } }
    items.each { |item| item.update!(details: item.details.merge("materials" => data)) }
    gateway = Appointments::PatientOrders.new
    previous = gateway.lock_current!(items.first.id)
    Patients::Registry.new(@a).update!(@patient.id, version: 0, values: { id_number: nil })
    items.first(2).each { |row| assert_equal [ 2 ], row.reload.details.dig("materials", "authorized_documents") }
    assert_equal [ 1, 2 ], items.last.reload.details.dig("materials", "authorized_documents")
    assert_equal 2, Log.where(action: "patient.invalidate").count
    assert_raises(Patients::Conflict) { gateway.replace_materials!(previous, data) }
    assert_raises(Patients::Denied) { gateway.replace_materials!(gateway.lock_current!(items.first.id), data) }
  end
end
