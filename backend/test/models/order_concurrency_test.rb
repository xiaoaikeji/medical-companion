require "test_helper"
require "timeout"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"

require_relative "../support/appointment_arrival"
require_relative "../support/appointment_refund"

class OrderConcurrencyTest < ActiveSupport::TestCase
  include AppointmentArrival
  include AppointmentRefund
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
    Log.where(category: "appointment", target_type: "Order", target_id: Order.where(user_id: accounts).select(:id)).delete_all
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

  test "two agents setting the first time serialize on the original order and only one handoff commits" do
    agents = %w[time_a time_b].map { |name| create_authorized_admin!(username: name, role: "customer_service") }
    order = untimed_order
    flow = Appointments::Scheduling
    slots = agents.map.with_index { |actor, i| flow.preview(actor, order.id, version: order.lock_version, at: @at + i.hours) }
    race(-> { flow.confirm!(agents.first, order.id, version: order.lock_version, ticket: slots.first.ticket) }) do
      assert_raises(Catalog::Error) { flow.confirm!(agents.last, order.id, version: order.lock_version, ticket: slots.last.ticket) }
    end
    assert_equal @at, order.reload.scheduled_at
    assert_equal [ agents.first.id ], Log.where(action: "appointment.time_set", target_id: order.id).pluck(:actor_id)
    assert_equal 1, Appointments::Calendar.for(taker_ids: [ @taker.id ]).size
  ensure
    Array(agents).each do |actor|
      Setting.where(key: "admin_user_access:#{actor.id}").delete_all
      actor.delete
    end
  end

  test "a competing booking in another app wins the worker before an agent can commit the preview" do
    agent = create_authorized_admin!(username: "time_c", role: "operator")
    order = untimed_order
    flow = Appointments::Scheduling
    slot = flow.preview(agent, order.id, version: order.lock_version, at: @at)
    race(-> { record(@c, "other", patient_id: @foreign.id, requested_taker_id: @taker.id) }) do
      assert_raises(Appointments::Matching::Conflict) { flow.confirm!(agent, order.id, version: order.lock_version, ticket: slot.ticket) }
    end
    assert_nil order.reload.scheduled_at
    assert_equal "time", order.details.dig("assignment", "handoff")
    assert_equal 1, Appointments::Calendar.for(taker_ids: [ @taker.id ]).size
    assert_empty Log.where(action: "appointment.time_set", target_id: order.id)
  ensure
    if agent
      Setting.where(key: "admin_user_access:#{agent.id}").delete_all
      agent.delete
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

  test "agents dispatching two app orders to the same worker serialize and only one reserves the slot" do
    agents = %w[invite_one invite_two].map { |name| create_authorized_admin!(username: name, role: "customer_service") }
    orders = [ [ @b, @buyer, @patient ], [ @c, @other, @foreign ] ].map do |session, buyer, patient|
      intake = Appointments::Intake.new(session)
      args = { key: "manual", values: @values.merge(patient_id: patient.id) }
      card = pass_card(holder: buyer)
      ticket = intake.preview(**args, choice: "card", card_id: card.id, bucket: "office").ticket
      order = intake.record!(**args, ticket: ticket)
      Appointments::Payment.new(session).cover!(order.id, ticket: ticket)
    end
    flow = Appointments::Dispatch
    calls = orders.zip(agents).map do |order, agent|
      selection = flow.candidates(agent, order.id, version: order.lock_version).sole
      -> { flow.invite!(agent, order.id, version: order.lock_version, ticket: selection.ticket) }
    end
    race(calls.first) { assert_raises(Appointments::Matching::Conflict) { calls.last.call } }
    assert_equal @taker.id, orders.first.reload.taker_id
    assert_nil orders.last.reload.taker_id
    assert_equal [ orders.first.id ], Appointments::Calendar.for(taker_ids: [ @taker.id ]).pluck(:order_id)
    assert_equal 2, PassEntry.where(user_id: [ @buyer.id, @other.id ], state: "held").count
  ensure
    Array(agents).each do |actor|
      Setting.where(key: "admin_user_access:#{actor.id}").delete_all
      actor.delete
    end
  end

  test "acceptance races a second session refusing and a stale operator withdrawal" do
    actor = create_authorized_admin!(username: "response_race", role: "operator")
    card = pass_card
    intake = Appointments::Intake.new(@a)
    input = { key: "reply", values: @values.merge(requested_taker_id: @taker.id) }
    ticket = intake.preview(**input, choice: "card", card_id: card.id, bucket: "office").ticket
    order = intake.record!(**input, ticket: ticket)
    Appointments::Payment.new(@a).cover!(order.id, ticket: ticket)
    flow = Appointments::Dispatch
    flow.direct!(order.id)
    args = { id: order.id, version: order.reload.lock_version, attempt: order.assignment["attempt_no"] }
    first, second = @apps.map { |app| appointment_session(app, @worker) }
    as_worker do
      race(-> { flow.respond!(first, **args, answer: :accept) }) do
        assert_raises(Patients::Denied) { flow.respond!(second, **args, answer: :decline, reason: "personal") }
      end
    end
    assert_raises(Catalog::Error) { flow.withdraw!(actor, order.id, **args.except(:id), reason: "verify") }
    assert_equal "accepted", order.reload.assignment["status"]
    assert_equal 1, Log.where(action: "appointment.accepted", target_id: order.id).count
    assert_equal "held", card.pass_entries.sole.state
    assert_equal :accepted, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
  ensure
    if actor
      Setting.where(key: "admin_user_access:#{actor.id}").delete_all
      actor.delete
    end
  end

  test "confirmed changes in two apps compete atomically and the losing order retains its original worker" do
    agent = create_authorized_admin!(username: "change_race", role: "customer_service")
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    @taker.update!(profile: { schedule: { weekly: { @at.to_date.cwday => [ { start: "08:00", end: "20:00" } ] } } })
    change = Appointments::Change
    target = @at + 4.hours
    calls = [ [ @b, @buyer, @patient, @at ], [ @c, @other, @foreign, @at + 2.hours ] ].map do |session, user, patient, original|
      intake = Appointments::Intake.new(session)
      args = { key: "change", values: @values.merge(requested_taker_id: @taker.id, patient_id: patient.id, at: original) }
      ticket = intake.preview(**args, choice: "card", card_id: pass_card(holder: user).id, bucket: "office").ticket
      order = intake.record!(**args, ticket: ticket)
      Appointments::Payment.new(session).cover!(order.id, ticket: ticket)
      Appointments::Dispatch.direct!(order.id)
      change.request!(session, order.id, version: order.reload.lock_version, kind: "reschedule", at: target)
      choice = change.options(agent, order.id, version: order.reload.lock_version, at: target).sole
      change.propose!(agent, order.id, version: order.lock_version, ticket: choice.ticket)
      reply = change.receive!(session, order.id, version: order.reload.lock_version)
      -> { change.respond!(session, order.id, version: reply[:version], decision: :agree) }
    end
    race(calls.first) { assert_raises(Catalog::Error) { calls.last.call } }
    assert_equal [ target, @at + 2.hours ], Appointments::Calendar.for(taker_ids: [ @taker.id ]).pluck(:start_at)
    assert_equal 2, PassEntry.where(user_id: [ @buyer.id, @other.id ], state: "held").count
  ensure
    if agent
      Setting.where(key: "admin_user_access:#{agent.id}").delete_all
      agent.delete
    end
  end

  test "a concurrent withdrawal cannot release a just accepted assignment" do
    actor = create_authorized_admin!(username: "withdraw_race", role: "operator")
    order = untimed_order
    slot = Appointments::Scheduling.preview(actor, order.id, version: order.lock_version, at: @at)
    Appointments::Scheduling.confirm!(actor, order.id, version: order.lock_version, ticket: slot.ticket)
    flow = Appointments::Dispatch
    flow.direct!(order.id)
    reply = { version: order.reload.lock_version, attempt: order.assignment["attempt_no"] }
    session = appointment_session(@apps.first, @worker)
    as_worker do
      race(-> { flow.respond!(session, id: order.id, **reply, answer: :accept) }) do
        assert_raises(Catalog::Error) { flow.withdraw!(actor, order.id, **reply, reason: "verify") }
      end
    end
    assert_equal "accepted", order.reload.assignment["status"]
    assert_equal :accepted, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
    assert_empty Log.where(action: "appointment.withdrawn", target_id: order.id)
  ensure
    if actor
      Setting.where(key: "admin_user_access:#{actor.id}").delete_all
      actor.delete
    end
  end

  test "duplicate direct workers serialize on the same settled order and publish one event" do
    order = untimed_order
    actor = create_authorized_admin!(username: "queue_test", role: "operator")
    schedule = Appointments::Scheduling
    slot = schedule.preview(actor, order.id, version: order.lock_version, at: @at)
    schedule.confirm!(actor, order.id, version: order.lock_version, ticket: slot.ticket)
    race(-> { Appointments::Dispatch.direct!(order.id) }) { Appointments::Dispatch.direct!(order.id) }
    assert_equal "converted", order.reload.assignment.dig("hold", "status")
    assert_equal 1, Log.where(action: "appointment.invited", target_id: order.id).count
    assert_equal 1, Appointments::Calendar.for(taker_ids: [ @taker.id ]).size
  ensure
    if actor
      Setting.where(key: "admin_user_access:#{actor.id}").delete_all
      actor.delete
    end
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

  test "two app sessions competing to cover one card produce one handoff and one pending redemption" do
    intake = Appointments::Intake.new(@a)
    input = { key: "card-race", values: @values.merge(requested_taker_id: @taker.id) }
    card = pass_card
    ticket = intake.preview(**input, choice: "card", card_id: card.id, bucket: "office").ticket
    order = intake.record!(**input, ticket: ticket)
    race(-> { Appointments::Payment.new(@a).cover!(order.id, ticket: ticket) }) do
      assert_equal "covered", Appointments::Payment.new(@b).cover!(order.id, ticket: ticket).payment_status
    end
    assert_equal "held", card.pass_entries.sole.state
    assert_equal 1, Log.where(target_type: "Order", target_id: order.id, action: "appointment.covered").count
    assert_equal :held, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:state]
  end

  test "two connections cannot reserve the same payment number before either source commits" do
    original = Payments.method(:generate_number)
    receiver = Appointments::PaymentReceiver
    order = record(@a, "number-race", requested_taker_id: @taker.id)
    pass = pass_card.pass_purchase
    first = "20261225100001000001"
    next_number = first.succ
    candidates = [ first, first, next_number ]
    Payments.define_singleton_method(:generate_number) { candidates.shift || raise("unexpected retry") }
    contender = nil
    Order.transaction do
      number = receiver.reserve_payment_number!
      order.update!(payment_no: number, payment: { channel: "wechat", mch_id: "987000", version: "v3",
        config_ref: "a" * 64, appid: @apps.first.appid, payer_id: "test", prepay_attempted: false })
      contender = Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          PassPurchase.transaction do
            refute Order.exists?(payment_no: first)
            pass.update!(payment_no: receiver.reserve_payment_number!)
          end
        end
      end
      Timeout.timeout(5) { contender.value }
    end
    assert_equal first, order.reload.payment_no
    assert_equal next_number, pass.reload.payment_no
    assert_empty candidates
  ensure
    Payments.define_singleton_method(:generate_number, original)
    contender&.join(5)
  end

  test "payment and close deliveries on separate connections serialize on the same original order" do
    order = record(@a, "payment-race", requested_taker_id: @taker.id)
    order.update!(payment_no: Payments.generate_number, payment: {
      channel: "wechat", mch_id: "987000", version: "v3", config_ref: "a" * 64,
      appid: @apps.first.appid, payer_id: "test", prepay_attempted: true
    })
    success = { kind: :payment, state: "SUCCESS", paid_cents: order.payable, transaction_id: "76500004", paid_at: Time.current }
    receiver = Appointments::PaymentReceiver
    race(-> { receiver.with_payment(order.payment_no) { |handler| handler.apply!(success) } }) do
      receiver.with_payment(order.payment_no) { |handler| handler.apply!(kind: :payment, state: "CLOSED") }
    end
    assert_equal "paid", order.reload.payment_status
    assert_equal "held", order.details.dig("assignment", "hold", "status")
    assert_equal 1, MarketingEvent.where(number: order.order_no, action: "settle").count
    assert_equal 1, Log.where(target_type: "Order", target_id: order.id, action: "appointment.paid").count
  end

  { "verify" => "cancel", "cancel" => "verify", "assist" => "verify", "double" => "verify" }.each do |first, rival|
    test "#{first} racing #{rival} yields a single start or a single release" do
      arrival_setup
      card = pass_card
      row = booked(card: card)
      travel_to @at
      confirmed(row)
      code = read_code(row)
      call = ->(action) { action.in?(%w[verify double]) ? verify(row, code) : handle(row, action) }
      as_worker do
        race(-> { call.call(first) }) { assert_raises(Patients::Denied, Catalog::Error) { call.call(rival) } }
      end
      assert_equal 1, MarketingEvent.where(kind: "plan", number: row.order_no, action: "use").count
      if first == "cancel"
        assert_equal "cancelled", row.reload.status
        assert_equal "closed", card.pass_entries.sole.state
        assert_nil card.reload.activated_at
        assert_nil row.fulfillment["started_at"]
      else
        assert_equal "in_service", row.reload.status
        assert_equal "confirmed", card.pass_entries.sole.state
        assert_equal @at, card.reload.activated_at
        assert_equal @at, Time.zone.iso8601(row.fulfillment["started_at"])
      end
    ensure
      clear_desk
    end
  end

  test "concurrent attempts cannot acquire the same payment and a callback racing a lookup credits once" do
    @desk = create_authorized_admin!(username: "refund_sender", role: "operator")
    order = received(record)
    order = Appointments::Cancellation.request!(@a, order.id, version: order.lock_version, reason: "time")
    service = Appointments::RefundReview
    item = service.approve!(@desk, order.id, ticket: service.preview(@desk, order.id).ticket)
    number = item["refund_no"]
    receiver = Appointments::PaymentReceiver
    runner = Appointments::RefundExecution.new(order.id, refund_no: number, http: Object.new)
    Payments::OrderLock.try_synchronize(:refund, order.payment_no) do
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          assert_raises(Payments::Unavailable) { runner.run! }
        end
      end.value
      runner.with_payment(order.payment_no) { |row| row.mark_refund_attempted!(number) }
    end
    action = lambda do
      receiver.with_payment(order.payment_no) do |row|
        row.refund(number)
        row.apply!(kind: :refund, refund_no: number, refund_cents: order.paid, payer_refund_cents: order.paid,
          state: "SUCCESS", refund_id: "500000000000101")
      end
    end
    race(action) { action.call }
    assert_equal 1, Log.where(target_id: order.id, action: "appointment.refund_sent").count
    assert_equal 1, Log.where(target_id: order.id, action: "appointment.refund_succeeded").count
    assert_equal order.paid, order.reload.refunded
  ensure
    clear_desk
  end

  test "two authorized reviewers serialize on the same original refund" do
    @desk = create_authorized_admin!(username: "refund_help", role: "customer_service")
    second = create_authorized_admin!(username: "refund_ops", role: "operator")
    row = received(record)
    row = Appointments::Cancellation.request!(@a, row.id, version: row.lock_version, reason: "time")
    service = Appointments::RefundReview
    first = service.preview(@desk, row.id)
    later = service.preview(second, row.id)
    race(-> { service.approve!(@desk, row.id, ticket: first.ticket) }) do
      assert_raises(Catalog::Error) { service.approve!(second, row.id, ticket: later.ticket) }
    end
    assert_equal @desk.id, row.reload.cancellation_request["reviewer_id"]
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.refund_approved").count
    assert_equal 0, row.refunded
  ensure
    clear_desk
    if second
      Setting.where(key: "admin_user_access:#{second.id}").delete_all
      second.delete
    end
  end

  %w[buyer worker duplicate].each do |winner|
    test "owner cancellation competes with #{winner} on the same accepted service" do
      arrival_setup
      card = pass_card
      row = booked(card: card)
      travel_to @at
      confirmed(row)
      code = read_code(row)
      cancel = -> { Appointments::Cancellation.request!(@a, row.id, version: row.lock_version, reason: "unneeded") }
      start = -> { verify(row, code) }
      as_worker do
        case winner
        when "worker" then race(start) { assert_raises(Catalog::Error) { cancel.call } }
        when "buyer" then race(cancel) { assert_raises(Patients::Denied) { start.call } }
        else
          race(cancel) { assert_equal "cancelled", cancel.call.status }
        end
      end
      assert_equal 1, MarketingEvent.where(kind: "plan", number: row.order_no, action: "use").count
      assert_equal winner == "worker" ? "confirmed" : "closed", card.pass_entries.sole.state
      assert_equal winner == "worker" ? "in_service" : "cancelled", row.reload.status
      assert_equal winner == "worker" ? 0 : 1, Log.where(action: "appointment.cancel_confirmed", target_id: row.id).count
      assert_nil card.reload.activated_at unless winner == "worker"
    ensure
      clear_desk
    end
  end

  test "simultaneous fourth and fifth wrong codes at the same version persist the pause" do
    arrival_setup
    row = booked
    travel_to @at
    confirmed(row)
    code = read_code(row)
    wrong = code.tr("0123456789", "1234567890")
    as_worker do
      3.times { assert_equal :incorrect, verify(row, wrong) }
      race(-> { assert_equal :incorrect, verify(row, wrong) }) { assert_equal :locked, verify(row, wrong) }
      assert_equal :paused, verify(row, code)
    end
    assert_equal 5, row.reload.fulfillment.dig("verification", "failures")
    assert_equal "scheduled", row.status
  ensure
    clear_desk
  end

  test "two buyer applications purchasing one agreement create a single temporary slot" do
    arrival_setup
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 30, unit_cents: 3000 }))
    row = booked
    travel_to @at
    confirmed(row)
    handle(row, "assist")
    owner = Appointments::Overtime.new(@a)
    args = { version: row.reload.lock_version, minutes: 30 }
    quote = owner.preview(row.id, **args)
    proposed = owner.propose!(row.id, **args, ticket: quote["ticket"])
    ok = as_worker { Appointments::Overtime.new(@session).agree!(row.id, version: proposed) }
    race(-> { owner.purchase!(row.id, version: ok) }) do
      assert_raises(Catalog::Error) { Appointments::Overtime.new(@b).purchase!(row.id, version: ok) }
    end
    assert_equal "pending_payment", Order.for_parents(row.id).sole.status
    assert_equal @at + 270.minutes, Appointments::Calendar.for(taker_ids: [ @taker.id ]).sole[:extended_until]
  ensure
    clear_desk
  end

  test "two reviewers and a simultaneous service credit serialize on the original worker" do
    arrival_setup
    policy = Setting.create!(key: "commission", settings: { rate_bps: 8000, settle_days: 0 })
    second = create_authorized_admin!(username: "second_review", role: "operator")
    first = booked(key: "first")
    other = booked(key: "other", at: @at + 2.days)
    service = booked(key: "service", at: @at + 3.days)
    [ first, other ].each do |row|
      travel_to row.scheduled_at
      Appointments::Cancellation.request!(@a, row.id, version: row.lock_version, reason: "time")
      file = Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/cover.jpg"), "image/jpeg")
      as_worker do
        Appointments::Compensation.request!(@session, row.id, attempt: row.assignment["attempt_no"], departed_at: Time.current - 20.minutes,
          journey: "已乘车前往", reason: "用户取消", photos: [ file ])
      end
      row.reload
    end
    approve = lambda do |admin, row|
      Appointments::CompensationReview.call(admin, row.id, version: row.lock_version, decision: "approved",
        amount: "30", reason: "核对行程凭据", checked: "1")
    end
    race(-> { approve.call(@desk, first) }) do
      assert_raises(Catalog::Error) { approve.call(second, first) }
    end
    assert_equal 3000, @worker.reload.balance
    travel_to service.scheduled_at
    confirmed(service)
    as_worker { verify(service, read_code(service)) }
    travel 5.hours
    as_worker { Appointments::Completion.submit!(@session, service.id, **current(service.reload)) }
    Appointments::Completion.confirm!(@a, service.id, version: service.reload.lock_version)
    race(-> { approve.call(second, other) }) { AppointmentCommissionWorker.new.perform(service.id) }
    assert_equal [ 6, 6, 1 ], Fund.where(user: @worker).order(:id).pluck(:kind)
    assert_equal 6000 + service.reload.details.dig("commission", "cents"), @worker.reload.balance
    assert_equal @worker.balance, Fund.where(user: @worker).sum(:amount)
    assert_equal 0, @worker.frozen_balance
    assert_equal 1, Log.where(target_type: "Order", target_id: first.id, action: "appointment.compensation_approved").count
  ensure
    [ first, other ].compact.each { |row| row.reload.compensation_photos.purge }
    Fund.where(user: @worker).delete_all
    policy&.delete
    Setting.where(key: "admin_user_access:#{second.id}").delete_all if second
    second&.delete
    clear_desk
  end

  test "two commission jobs wait on the same account and post one credit" do
    arrival_setup
    policy = Setting.create!(key: "commission", settings: { rate_bps: 8000, settle_days: 0 })
    row = booked
    travel_to @at
    confirmed(row)
    as_worker { verify(row, read_code(row)) }
    travel 5.hours
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    scheduled = []
    worker = AppointmentCommissionWorker
    original = worker.method(:perform_at)
    begin
      worker.define_singleton_method(:perform_at) { |due, id| scheduled << [ due, id ] }
      Order.transaction do
        Appointments::Completion.confirm!(@a, row.id, version: row.reload.lock_version)
        assert_empty scheduled
        raise ActiveRecord::Rollback
      end
      assert_empty scheduled
      Appointments::Completion.confirm!(@a, row.id, version: row.reload.lock_version)
      assert_equal [ [ row.reload.completed_at, row.id ] ], scheduled
    ensure
      worker.define_singleton_method(:perform_at, original)
    end
    job = -> { worker.new.perform(row.id) }
    race(job, &job)
    fund = Fund.where(order: row).sole
    assert_equal fund.amount, @worker.reload.balance
    assert_equal 1, Log.where(target_type: "Order", target_id: row.id, action: "appointment.commission_paid").count
  ensure
    Fund.where(user: @worker).delete_all
    policy&.delete
    clear_desk
  end

  test "manual bank applications share one balance and serialize with review, withdrawal and loss of access" do
    arrival_setup
    policy = Setting.create!(key: "commission", settings: { rate_bps: 8000, settle_days: 0 })
    rules = Setting.create!(key: "withdrawal", settings: { daily_limit: 3, channels: { bank: { enabled: true } } })
    operator = create_authorized_admin!(username: "bank_review", role: "operator")
    row = booked
    travel_to @at
    confirmed(row)
    as_worker { verify(row, read_code(row)) }
    travel 5.hours
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    Appointments::Completion.confirm!(@a, row.id, version: row.reload.lock_version)
    assert_equal :paid, Appointments::CommissionSettlement.call(row.id)
    amount = @worker.reload.balance
    wallet = Withdrawals::Wallet.new(@session)
    other = Withdrawals::Wallet.new(appointment_session(@apps.first, @worker))
    request = lambda do |account, key, service|
      quote = service.preview(key: key, channel: "bank", amount: amount, account: account)
      -> { service.request!(ticket: quote.fetch("ticket"), account: account) }
    end
    review = lambda do |receipt|
      application = Withdrawal.find_by!(withdrawal_no: receipt.fetch(:number))
      ticket = Withdrawals::Handling.ticket(application, operator)
      handling = Withdrawals::Handling.new(operator, application.id)
      stamp = handling.verify!(ticket).fetch(:stamp)
      -> { handling.call(ticket: ticket, stamp: stamp, decision: "approve", checked: "1") }
    end
    card = { "account" => "6222999988881234" }
    submit = request.call(card, "retry", wallet)
    receipt = nil
    race(-> { receipt = submit.call }) { assert_equal receipt, submit.call }
    approve = review.call(receipt)
    race(-> { other.cancel!(receipt[:number]) }) { assert_raises(Catalog::Error, &approve) }
    assert_equal [ amount, 0 ], @worker.reload.values_at(:balance, :frozen_balance)

    submit = request.call(card, "original", wallet)
    competing = request.call({ "account" => "6222000000001234" }, "second", other)
    race(-> { receipt = submit.call }) { assert_raises(Catalog::Error, &competing) }
    approve = review.call(receipt)
    race(approve) { assert_raises(Catalog::Error) { other.cancel!(receipt[:number]) } }
    application = Withdrawal.find_by!(withdrawal_no: receipt[:number])
    ticket = Withdrawals::Handling.ticket(application, operator)
    race(-> { @worker.update!(status: "disabled") }) do
      assert_raises(Catalog::Error) { Withdrawals::Handling.new(operator, application.id).call(ticket: ticket, decision: "start", checked: "1") }
    end
    assert_equal [ 6, 1 ], Withdrawal.where(user: @worker).order(:id).pluck(:status)
    assert_equal card, application.reload.verified_destination
    assert_equal [ 0, amount ], @worker.reload.values_at(:balance, :frozen_balance)
    assert_equal [ 1, 2, 3, 2 ], Fund.where(user: @worker).order(:id).pluck(:kind)
  ensure
    Fund.where(user: @worker).delete_all
    applications = Withdrawal.where(user: @worker)
    Log.where(target_type: "Withdrawal", target_id: applications.select(:id)).delete_all
    applications.delete_all
    rules&.delete
    policy&.delete
    Setting.where(key: "admin_user_access:#{operator.id}").delete_all if operator
    operator&.delete
    clear_desk
  end

  test "worker completion competes with interruption and the due task competes with manual confirmation" do
    arrival_setup
    flow = Appointments::Completion
    row = booked
    travel_to @at
    confirmed(row)
    as_worker { verify(row, read_code(row)) }
    travel_to @at + 5.hours
    args = current(row.reload)
    as_worker do
      race(-> { flow.submit!(@session, row.id, **args) }) do
        assert_raises(Catalog::Error) { flow.interrupt!(@session, row.id, **args, reason: "无法继续") }
      end
    end
    version = row.reload.lock_version
    travel 24.hours
    race(-> { flow.confirm!(@a, row.id, version: version) }) { flow.recheck!(row.id, automatic: true) }
    assert_equal "confirmed", row.reload.fulfillment["completion_method"]
    assert_equal 1, MarketingEvent.where(action: "complete", number: row.order_no).count
    assert_equal 1, Log.where(target_type: "Order", target_id: row.id, action: %w[appointment.confirmed appointment.auto_completed]).count
  ensure
    clear_desk
  end

  test "service refund replays wait for the same owner lock and a rival cannot reserve the same capacity" do
    arrival_setup
    @service.update!(price: 29800)
    row = received(record(@a, "after", service_version: @service.lock_version, requested_taker_id: @taker.id))
    Appointments::Dispatch.direct!(row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: row.id, **current(row.reload), answer: :accept) }
    travel_to @at
    confirmed(row.reload)
    as_worker { verify(row, read_code(row)) }
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    flow = Appointments::ServiceRefund
    first = flow.preview(@a, row.id, requested_cents: 9800).fetch("ticket")
    submit = ->(actor, ticket) { flow.request!(actor, row.id, ticket: ticket, reason: "核对实际服务情况") }
    accepted = nil
    travel 24.hours
    race(-> { accepted = submit.call(@a, first) }) { Appointments::Completion.recheck!(row.id, automatic: true) }
    assert_equal "pending_completion", row.reload.status
    assert_equal 0, row.fulfillment["completion_remaining_seconds"]
    second_key = flow.preview(@a, row.id, requested_cents: 1).fetch("ticket")
    race(-> { accepted = submit.call(@a, second_key) }) { assert_equal accepted, submit.call(@b, second_key) }
    second = flow.preview(@b, row.id).fetch("ticket")
    rival = flow.preview(@a, row.id, requested_cents: 20001).fetch("ticket")
    race(-> { submit.call(@b, second) }) { assert_raises(Catalog::Error) { submit.call(@a, rival) } }
    assert_equal [ 9800, 1, 19999 ], row.reload.service_refunds.pluck("amount_cents")
    assert_equal 3, Log.where(action: "appointment.service_refund", target_type: "Order", target_id: row.id).count
    assert_equal 1, Log.where(action: "appointment.completion_paused", target_type: "Order", target_id: row.id).count
  ensure
    clear_desk
  end

  test "two staff race to approve or reject the same service refund" do
    arrival_setup
    @service.update!(price: 29800)
    row = received(record(@a, "review", service_version: @service.lock_version, requested_taker_id: @taker.id))
    Appointments::Dispatch.direct!(row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: row.id, **current(row.reload), answer: :accept) }
    travel_to @at
    confirmed(row.reload)
    as_worker { verify(row, read_code(row)) }
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    flow = Appointments::ServiceRefund
    proof = flow.preview(@a, row.id, requested_cents: 3500).fetch("ticket")
    number = flow.request!(@a, row.id, ticket: proof, reason: "核实检查环节").fetch("refund_no")
    second = create_authorized_admin!(username: "second_review", role: "operator")
    review = Appointments::ServiceRefundReview
    approve = review.preview(@desk, row.id, number: number)
    reject = review.preview(second, row.id, number: number, decision: "reject")
    race(-> { review.decide!(@desk, row.id, number: number, ticket: approve.ticket) }) do
      assert_raises(Catalog::Error) do
        review.decide!(second, row.id, number: number, decision: "reject", ticket: reject.ticket, note: "已核实")
      end
    end
    assert_equal "approved", row.reload.service_refunds.sole["status"]
    assert_equal @desk.id, row.service_refunds.sole["reviewer_id"]
    runner = Appointments::ServiceRefundExecution.new(row.id, refund_no: number, http: Object.new)
    Payments::OrderLock.try_synchronize(:refund, row.payment_no) do
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          assert_raises(Payments::Unavailable) { runner.run! }
        end
      end.value
      runner.with_payment(row.payment_no) { |record| record.mark_refund_attempted!(number) }
    end
    action = lambda do
      Appointments::PaymentReceiver.with_payment(row.payment_no) do |record|
        record.refund(number)
        record.apply!(kind: :refund, refund_no: number, refund_cents: 3500, payer_refund_cents: 3500,
          state: "SUCCESS", refund_id: "500000000000102")
      end
    end
    race(action) { action.call }
    assert_equal 3500, row.reload.refunded
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.refund_succeeded").count
    assert_equal 1, Log.where(action: %w[appointment.service_approved appointment.service_rejected], target_type: "Order", target_id: row.id).count
  ensure
    if second
      Setting.where(key: "admin_user_access:#{second.id}").delete_all
      second.delete
    end
    clear_desk
  end

  test "pass purchase double intake and competing reviews only retire or release one set of shares" do
    arrival_setup
    other = create_authorized_admin!(username: "card_reviewer", role: "operator")
    group = { title: "门诊", items: [ @service.code ], units: 3, durations: { @service.code => @service.duration } }
    plan = MarketingOffer.create!(kind: "plan", enabled: true, name: "陪诊三次卡",
      terms: { groups: { office: group }, price: 90000, activation: "first", days: 60 })
    offer = MarketingOffer.create!(name: "购卡抵扣券", kind: "coupon", enabled: true, terms: {})
    coupon = Coupon.create!(user: @buyer, app: @apps.first, marketing_offer: offer, state: "available", source: "claim",
      starts_at: 1.day.ago, expires_at: 2.days.from_now,
      snapshot: { name: offer.name, scope: "plans", plans: [ plan.id ], minimum: 0, discount: 90000, points: false })
    options = { user: @buyer, offer: plan, coupon: coupon }
    row = Marketing::Passes.reserve!(**options, version: plan.lock_version, number: SecureRandom.hex, app: @apps.first,
      expected: Marketing::Passes.price(**options))
    card = Marketing::Passes.settle!(purchase: row, outcome: "paid", cents: 0, paid_at: Time.current)
    intake = PassSales::Request
    ticket = intake.preview(@a, row.id, action: "void")["ticket"]
    first = nil
    claim = ->(session) { intake.request!(session, row.id, ticket: ticket, reason: "近期不便使用") }
    race(-> { first = claim.call(@a) }) { assert_equal first, claim.call(@b) }
    assert_equal 1, row.reload.refund_items.size
    assert_equal "held", card.reload.status
    args = { number: first.fetch("refund_no"), changes: { "party" => "user" } }
    desk = PassSales::Review.preview(@desk, row.id, **args)
    rival = PassSales::Review.preview(other, row.id, **args)
    race(-> { PassSales::Review.decide!(@desk, row.id, ticket: desk.ticket, **args) }) do
      assert_raises(Catalog::Error) { PassSales::Review.decide!(other, row.id, ticket: rival.ticket, **args) }
    end
    assert_equal 1, card.pass_entries.where(state: "confirmed").count
    assert_equal 1, MarketingEvent.where(coupon: coupon, action: "return").count
    assert_equal "available", coupon.reload.status
    assert_equal "none", row.reload.refund_status
    assert_equal "retired", row.state
  ensure
    if other
      Setting.where(key: "admin_user_access:#{other.id}").delete_all
      other.delete
    end
    Log.where(category: "plan", target_id: @buyer.id, target_type: "User").delete_all
    clear_desk
  end

  test "two handlers and a card refund serialize on the original redemption" do
    arrival_setup
    sample = pass_card.pass_purchase
    snapshot = sample.snapshot.deep_dup
    snapshot["groups"]["office"]["units"] = 2
    purchase = PassPurchase.create!(user: @buyer, app: @apps.first, marketing_offer: sample.marketing_offer,
      number: SecureRandom.hex, paid: 18000, paid_at: Time.current, state: "paid", snapshot: snapshot)
    card = PassCard.create!(pass_purchase: purchase, holder: @buyer, activate_by: @at + 1.day)
    row = booked(card: card)
    travel_to @at
    confirmed(row)
    as_worker { verify(row, read_code(row)) }
    travel 4.hours
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    Appointments::Completion.confirm!(@a, row.id, version: row.reload.lock_version)
    flow = Appointments::PassReturn
    proof = flow.preview(@a, row.id).fetch("ticket")
    claim = nil
    race(-> { claim = flow.request!(@a, row.id, ticket: proof, reason: "核实陪诊情况") }) do
      assert_raises(Marketing::Denied) do
        Marketing::Passes.request_refund!(card: card, user: @buyer, bucket: "office", units: 1, cents: 9000, number: "card")
      end
    end
    assert_equal claim, flow.request!(@b, row.id, ticket: proof, reason: "核实陪诊情况")
    second = create_authorized_admin!(username: "other_pass", role: "operator")
    number = claim.fetch("number")
    review = Appointments::PassReturnReview
    first = review.preview(@desk, row.id, number: number)
    other = review.preview(second, row.id, number: number)
    race(-> { review.decide!(@desk, row.id, number: number, ticket: first.ticket) }) do
      assert_raises(Catalog::Error) { review.decide!(second, row.id, number: number, ticket: other.ticket) }
    end
    assert_equal "succeeded", row.reload.pass_returns.sole["status"]
    assert_equal 2, card.reload.remaining["office"]
    assert_equal 1, MarketingEvent.where(number: row.order_no, action: "return_use").count
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.pass_return_approved").count
    assert_equal 1, MembershipRecord.where(user: @buyer, kind: "refund", state: "success").count
  ensure
    if second
      Setting.where(key: "admin_user_access:#{second.id}").delete_all
      second.delete
    end
    Log.where(target_type: "User", target_id: @buyer.id, category: %w[plan membership]).delete_all
    MarketingEvent.where(user: @buyer, action: "return_use").delete_all
    MembershipEvent.where(user: @buyer).delete_all
    MembershipRecord.where(user: @buyer).delete_all
    clear_desk
  end

  test "two apps and two handlers cannot repeat a covered appointment return" do
    arrival_setup
    row = booked
    travel_to @at
    confirmed(row)
    as_worker { verify(row, read_code(row)) }
    travel 4.hours
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    Appointments::Completion.confirm!(@a, row.id, version: row.reload.lock_version)
    flow = Appointments::BenefitRequest
    proof = flow.preview(@a, row.id).fetch("ticket")
    submit = ->(session) { flow.request!(session, row.id, ticket: proof, reason: "核实陪诊情况") }
    claim = nil
    race(-> { claim = submit.call(@a) }) { assert_equal claim, submit.call(@b) }
    number = claim.fetch("number")
    second = create_authorized_admin!(username: "other_benefit", role: "operator")
    review = Appointments::BenefitReview
    first = review.preview(@desk, row.id, number: number)
    other = review.preview(second, row.id, number: number)
    race(-> { review.decide!(@desk, row.id, number: number, ticket: first.ticket) }) do
      assert_raises(Catalog::Error) { review.decide!(second, row.id, number: number, ticket: other.ticket) }
    end
    assert_equal "succeeded", row.reload.benefit_reviews.sole["status"]
    assert_equal 1, MarketingEvent.where(number: row.order_no, action: "return").count
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.benefit_approved").count
  ensure
    if second
      Setting.where(key: "admin_user_access:#{second.id}").delete_all
      second.delete
    end
    clear_desk
  end

  test "two apps and two reviewers serialize one overtime reservation and decision" do
    arrival_setup
    @service.update!(rules: @service.rules.merge("overtime" => { unit_minutes: 60, unit_cents: 5000 }))
    row = booked
    travel_to @at
    confirmed(row)
    handle(row, "assist")
    owner = Appointments::Overtime.new(@a)
    args = { version: row.reload.lock_version, minutes: 60 }
    proposed = owner.propose!(row.id, **args, ticket: owner.preview(row.id, **args)["ticket"])
    worker = Appointments::Overtime.new(@session)
    agreed = as_worker { worker.agree!(row.id, version: proposed) }
    segment = received(Order.find(owner.purchase!(row.id, version: agreed)))
    args[:version] = row.reload.lock_version
    proposed = owner.propose!(row.id, **args, ticket: owner.preview(row.id, **args)["ticket"])
    agreed = as_worker { worker.agree!(row.id, version: proposed) }
    sibling = received(Order.find(owner.purchase!(row.id, version: agreed)))
    [ segment, sibling ].each do |part|
      travel_to part.scheduled_at
      as_worker { worker.enter!(row.id, version: row.reload.lock_version, segment: part.id) }
      travel 1.hour
      as_worker { worker.finish!(row.id, version: row.reload.lock_version, segment: part.id) }
    end
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    flow = Appointments::OvertimeRefund
    quote = flow.preview(@a, row.id, segment: segment.id, requested_cents: 4000)
    rival = flow.preview(@b, row.id, segment: segment.id, requested_cents: 3000)
    send_claim = ->(session, plan) { flow.request!(session, row.id, segment: segment.id, ticket: plan["ticket"], reason: "请核对加时") }
    accepted = nil
    race(-> { accepted = send_claim.call(@a, quote) }) do
      assert_raises(Catalog::Error) { send_claim.call(@b, rival) }
      assert_equal accepted, send_claim.call(@b, quote)
    end
    second = create_authorized_admin!(username: "extra_approval", role: "operator")
    review = Appointments::OvertimeRefundReview
    request = { segment: segment.id, number: accepted.fetch("refund_no") }
    approve = review.preview(@desk, row.id, **request)
    reject = review.preview(second, row.id, **request, decision: "reject")
    race(-> { review.decide!(@desk, row.id, **request, ticket: approve.ticket) }) do
      assert_raises(Catalog::Error) do
        review.decide!(second, row.id, **request, decision: "reject", ticket: reject.ticket, note: "已核实")
      end
    end
    assert_equal [ "approved", 4000 ], segment.reload.overtime_refunds.sole.values_at("status", "amount_cents")
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.extra_refund").count
    assert_equal 1, Log.where(target_id: row.id, action: %w[appointment.extra_approved appointment.extra_rejected]).count
    number = request[:number]
    runner = Appointments::OvertimeRefundExecution.new(row.id, segment: segment.id, refund_no: number, http: Object.new)
    other_plan = flow.preview(@a, row.id, segment: sibling.id, requested_cents: 4000)
    other = flow.request!(@a, row.id, segment: sibling.id, ticket: other_plan["ticket"], reason: "核实第二段")
    sibling_request = { segment: sibling.id, number: other.fetch("refund_no") }
    quote = review.preview(second, row.id, **sibling_request)
    review.decide!(second, row.id, **sibling_request, ticket: quote.ticket)
    other_runner = Appointments::OvertimeRefundExecution.new(row.id, segment: sibling.id, refund_no: other["refund_no"], http: Object.new)
    Payments::OrderLock.try_synchronize(:appointment_refund, row.id) do
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          assert_raises(Payments::Unavailable) { other_runner.run! }
        end
      end.value
    end
    race(-> { runner.with_payment(segment.payment_no) { |record| record.mark_refund_attempted!(number) } }) do
      assert_raises(Payments::Unavailable) do
        other_runner.with_payment(sibling.payment_no) { |record| record.mark_refund_attempted!(other["refund_no"]) }
      end
    end
    assert_equal "approved", sibling.reload.overtime_refunds.sole["status"]
    result = lambda do
      Appointments::PaymentReceiver.with_payment(segment.payment_no) do |record|
        record.refund(number)
        record.apply!(kind: :refund, refund_no: number, refund_cents: 4000, payer_refund_cents: 3990,
          state: "SUCCESS", refund_id: "500000000000103")
      end
    end
    race(result) { result.call }
    assert_equal 4000, segment.reload.refunded
    assert_equal 1, Log.where(target_id: row.id, action: "appointment.extra_refund_succeeded").count
  ensure
    if second
      Setting.where(key: "admin_user_access:#{second.id}").delete_all
      second.delete
    end
    clear_desk
  end

  test "fee confirmations, upgrade against a refund and two reviewers serialize on the buyer" do
    %w[appointment_cash wechat_http_test wechat_pay_protocol].each { |name| require_relative "../support/#{name}" }
    extend AppointmentCash, WechatHttpTest, WechatPayProtocol
    install_wechat_stubs
    settings = Setting.where("key = 'membership' OR key LIKE 'wechat_pay%'")
    previous = settings.pluck(:id, :settings).to_h
    prior_log = Log.maximum(:id).to_i
    arrival_setup
    manager = create_authorized_admin!(username: "fee_super", role: "super_admin")
    levels = %w[silver gold].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[白银 黄金][i], "enabled" => true, "rank" => i + 1,
        "auto" => false, "plan" => "vip-#{code}", "price" => [ 3900, 9900 ][i] }
    end
    Memberships::Rules.publish!(actor: manager, version: Memberships::Rules.current.version,
      basis: "count", mode: "difference", levels: levels, reason: "升级")
    @mini_program = @apps.first
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @identity.update!(last_sign_in_at: Time.current)
    @transaction = "420000000000000000127"
    generate_payment_keys
    configure("v3")
    sale = MembershipFees::Purchase
    request = MembershipFees::Request
    review = MembershipFees::Review
    offer = sale.quote(@a, "silver")
    row = nil
    buy = -> { sale.confirm!(@a, ticket: offer.fetch("ticket")) }
    race(-> { row = buy.call }) { assert_equal row.id, buy.call.id }
    stub_wechat("v3", :post, "/v3/pay/transactions/jsapi") { { "prepay_id" => "wx_test_upgrade" } }
    MembershipFees::Checkout.new(@a, http: HttpConnection).checkout!(row.id, client_ip: "127.0.0.1")
    travel 2.seconds do
      row.reload
      body, headers = notification_packet("v3", "payment", data(row))
      Payments.new.receive(version: "v3", config_ref: row.payment["config_ref"], kind: "payment", body: body, headers: headers)
    end
    assert_equal "active", row.reload.state
    upgrade = sale.quote(@a, "gold")
    claim = request.preview(@b, row.id, intent: "end")
    number = nil
    race(-> { number = request.request!(@b, row.id, ticket: claim["ticket"], reason: "取消升级")["refund_no"] }) do
      assert_raises(Memberships::Conflict) { sale.confirm!(@a, ticket: upgrade["ticket"]) }
    end
    one = review.preview(@desk, row.id, number: number)
    two = review.preview(manager, row.id, number: number)
    race(-> { review.decide!(@desk, row.id, number: number, ticket: one.ticket) }) do
      assert_raises(Catalog::Error) { review.decide!(manager, row.id, number: number, ticket: two.ticket) }
    end
    assert_equal 1, row.refunds.where(state: "approved").count
    assert_equal 1, MembershipRecord.fees.where(user: @buyer).count
    assert_equal 1, MembershipEvent.where(action: "review", user: @buyer).count
  ensure
    remove_wechat_stubs
    Log.where(category: "membership", target_type: "User", target_id: @buyer.id).delete_all
    MembershipEvent.where(user: @buyer).delete_all
    MembershipRecord.where(user: @buyer).delete_all
    if previous
      Log.where(target_type: "Setting", target_id: settings.select(:id), action: %w[membership.configure wechat_pay.update])
        .where("id > ?", prior_log).delete_all
      settings.where.not(id: previous.keys).delete_all
      previous.each { |id, data| Setting.where(id: id).update_all(settings: data) }
    end
    if manager
      Setting.where(key: "admin_user_access:#{manager.id}").delete_all
      manager.delete
    end
    clear_desk
  end

  private

  def clear_desk
    return unless @desk
    Setting.where(key: "admin_user_access:#{@desk.id}").delete_all
    @desk.delete
  end

  def untimed_order
    intake = Appointments::Intake.new(@b)
    args = { key: "settime", values: @values.merge(at: nil, requested_taker_id: @taker.id) }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
    original = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@a).cover!(original.id, ticket: ticket)
  end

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
