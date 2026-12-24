module AppointmentService
  extend ActiveSupport::Concern

  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include AppointmentCash
  include WechatHttpTest
  include WechatPayProtocol

  included do
    include Devise::Test::IntegrationHelpers
    setup do
      install_wechat_stubs
      prepare_appointments
      arrival_setup
      @service.update!(price: 29800, rules: @service.rules.merge("overtime" => { unit_minutes: 60, unit_cents: 5000 }))
      @mini_program = @apps.first
      @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
      @identity.update!(last_sign_in_at: Time.current)
      @pay = Appointments::Payment.new(@a)
      @intake = Appointments::Intake.new(@a)
      @transaction = "420000000000000000001"
      @owner = Appointments::Overtime.new(@a)
      @person = Appointments::Overtime.new(@session)
    end

    teardown { remove_wechat_stubs }
  end

  private

  def serving(cash: false)
    if cash
      @values[:service_version] = @service.lock_version
      @row = submit
      start(@row)
      notify(@row, data(@row))
      assert_response :success
      Appointments::Dispatch.direct!(@row.id)
      as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    else
      @row = booked
    end
    begin_service
  end

  def begin_service
    travel_to @at + 10.minutes
    confirmed(@row.reload)
    as_worker { assert_equal :started, verify(@row, read_code(@row)) }
    @row.reload
  end

  def preview(minutes = 60) = @owner.preview(@row.id, version: version, minutes: minutes)
  def propose(info, minutes = 60) = @owner.propose!(@row.id, version: version, minutes: minutes, ticket: info.fetch("ticket"))
  def ledger = Appointments::OvertimeLedger.new(@row.reload)
  def calendar = Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole
  def version = @row.reload.lock_version

  def reserve
    offer = propose(preview)
    ok = as_worker { @person.agree!(@row.id, version: offer) }
    Order.find(@owner.purchase!(@row.id, version: ok))
  end

  def settle(extra, setup: true)
    start(extra, setup: setup)
    @transaction = @transaction.next
    notify(extra, data(extra))
    assert_response :success
    assert_equal "paid", extra.reload.payment_status
    extra
  end

  def enter(row) = as_worker { @person.enter!(@row.id, version: version, segment: row.id) }
  def finish(row) = as_worker { @person.finish!(@row.id, version: version, segment: row.id) }

  def review(row, decision)
    Appointments::OvertimeReview.record!(@desk, @row.id, version: version, segment: row.id, decision: decision,
      checks: %w[usage receipt], note: "已向双方核实实际服务情况与交易")
  end
end
