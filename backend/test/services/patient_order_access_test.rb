require "test_helper"

class PatientOrderAccessTest < ActiveSupport::TestCase
  Access = Patients::OrderAccess

  # Keep only synthetic materials in transactional test rows. No order tables,
  # real assignments or identity numbers are needed to exercise this contract.
  class Ledger
    attr_accessor :acting, :fail_at
    attr_reader :facts

    def initialize
      @acting = true
      @facts = {}
    end

    def add(fact, required: [ 1, 2 ], view: [ 1, 2 ])
      @facts[fact.id] = fact
      data = Access.requirements(fact, required: required, to_view: view)
      Setting.create!(key: "patient-test-#{fact.id}", settings: data.merge("version" => 1))
    end

    def lock_current!(id)
      row = record(id).settings
      @facts.fetch(id).with(version: row.fetch("version"), materials: row.except("version"))
    end

    def lock_open_for!(patient:)
      @facts.keys.sort.map { |id| lock_current!(id) }.select { |f| f.patient_id == patient.id && !f.ended_at }
    end

    def current_taker?(identity, taker) = acting && identity.user_id == taker.user_id

    def replace_materials!(fact, data, session: nil)
      return false if fact.id == fail_at || lock_current!(fact.id).version != fact.version

      record(fact.id).update!(settings: data.merge("version" => fact.version + 1))
    end

    def record(id) = Setting.lock.find_by!(key: "patient-test-#{id}")
  end

  setup do
    @app = App.create!(provider: "wechat", status: "active", appid: "auth-test")
    @owner, @worker, @other = %w[陈 林 吴].map { |n| User.create!(platform: "wechat", nickname: n) }
    @area = Area.create!(src: "fixture", src_id: 101, fullname: "青山", name: "青山")
    @taker = taker(@worker)
    @source = Ledger.new
    @session = session(@owner)
    @registry = Patients::Registry.new(@session, orders: @source)
    @patient = @registry.create!({ name: "小陈", id_number: "DEMO-1111", insurance_number: "DEMO-2222" })
    @buyer = Access.new(@session, source: @source)
    @reader = Access.new(session(@worker), source: @source)
    @fact = Access::Facts.new(id: 1, version: 1, user_id: @owner.id, patient_id: @patient[:id], service_id: 3,
      hospital_id: 4, campus_id: 5, location_revision: 0, taker_id: @taker.id, taker_user_id: @worker.id,
      attempt_no: "A", assignment: "accepted", status: "scheduled", ended_at: nil, eligible: true, materials: nil)
    @source.add(@fact)
    @source.add(@fact.with(id: 2))
  end

  test "a grant applies to one item on one order and stale requests never overwrite later changes" do
    assert_raises(Patients::Denied) { Access.new(@session).review(1) }
    assert_raises(Patients::Denied) { @reader.review(1) }
    assert_raises(Patients::Denied) { @buyer.read!(1, **round_for(1), type: 1) }
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    assert_raises(Patients::Conflict) { @reader.check_materials!(1, **round_for(1)) }
    ticket = @buyer.review(1)[:ticket]
    @buyer.decide!(1, type: 1, allow: true, ticket: ticket)
    assert_raises(Patients::Conflict) { @buyer.decide!(1, type: 2, allow: true, ticket: ticket) }
    assert_raises(Patients::Conflict) { @buyer.decide!(2, type: 1, allow: true, ticket: ticket) }
    assert_equal "DEMO-1111", @reader.read!(1, **round_for(1), type: 1)
    assert_raises(Patients::Denied) { @reader.read!(2, **round_for(2), type: 1) }
    decide(1, 2)
    assert @reader.check_materials!(1, **round_for(1))
    decide(1, 1, false)
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    assert_equal "DEMO-2222", @reader.read!(1, **round_for(1), type: 2)
    assert_equal [ 1 ], @buyer.review(1)[:pending]
    refute_match(/DEMO-/, [ @buyer.review(1), @source.record(1).settings, Log.pluck(:details) ].to_s)
  end

  test "correcting or clearing invalidates one item on all open orders, failed changes roll back" do
    [ 1, 2 ].each { |id| [ 1, 2 ].each { |type| decide(id, type) } }
    old = @buyer.review(2)[:ticket]
    @source.fail_at = 2
    assert_raises(Patients::Denied) { correct(0, "DEMO-3333") }
    assert_equal [ 1, 2 ], @buyer.review(1)[:authorized]
    assert_equal "DEMO-1111", @reader.read!(1, **round_for(1), type: 1)
    assert_equal 0, Log.where(action: "patient.invalidate").count
    @source.fail_at = nil
    correct(0, "DEMO-3333")
    assert_equal 2, Log.where(action: "patient.invalidate").count
    assert_raises(Patients::Conflict) { @buyer.decide!(2, type: 1, allow: true, ticket: old) }
    correct(1, "DEMO-1111")
    [ 1, 2 ].each do |id|
      assert_equal [ 2 ], @source.lock_current!(id).materials["authorized_documents"]
      assert_equal [ 1 ], @buyer.review(id)[:pending]
      assert_raises(Patients::Denied) { @reader.read!(id, **round_for(id), type: 1) }
      assert_equal "DEMO-2222", @reader.read!(id, **round_for(id), type: 2)
    end
    decide(1, 1)
    correct(2, " ")
    assert_equal [ 1 ], @buyer.review(1)[:missing]
    assert_raises(Patients::Conflict) { @reader.check_materials!(1, **round_for(1)) }
    assert_raises(Patients::Denied) { decide(1, 1) }
    assert_equal [ 2 ], @buyer.review(1)[:authorized]
  end

  test "required and readable are separate, context changes force rechecking, reassignment never inherits" do
    @source.add(@fact.with(id: 3), view: [])
    assert @reader.check_materials!(3, **round_for(3))
    assert_raises(Patients::Denied) { decide(3, 1) }
    assert_raises(Patients::Denied) { Access.requirements(@fact, required: [ 2 ], to_view: [ 1 ]) }
    decide(1, 1)
    ticket = @buyer.review(1)[:ticket]
    [ { hospital_id: 9 }, { campus_id: 6 }, { patient_id: 99 }, { location_revision: 1 }, { service_id: 8 } ].each do |values|
      @source.facts[1] = @fact.with(**values)
      assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
      assert_raises(Patients::Denied) { @buyer.review(1) }
    end
    other = Access.new(session(@other), source: @source)
    @source.facts[1] = @fact.with(taker_id: taker(@other).id, taker_user_id: @other.id, attempt_no: "B")
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    assert_raises(Patients::Denied) { other.read!(1, **round_for(1), type: 1) }
    assert_raises(Patients::Conflict) { @buyer.decide!(1, type: 1, allow: true, ticket: ticket) }
    decide(1, 1)
    assert_equal "DEMO-1111", other.read!(1, **round_for(1), type: 1)
  end

  test "every read rechecks invitation, end, role, eligibility, owner, taker and session" do
    decide(1, 1)
    [ { assignment: "invited" }, { assignment: "withdrawn" }, { eligible: false }, { status: "pending_completion" },
      { status: "cancelled" }, { ended_at: Time.current }, { status: "terminated" }, { attempt_no: "B" } ].each do |values|
      @source.facts[1] = @fact.with(**values)
      assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    end
    @source.facts[1] = @fact
    @source.acting = false
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    @source.acting = true
    @taker.update!(status: 3)
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    @taker.update!(status: 1)
    @owner.update!(status: "disabled")
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    @owner.update!(status: "active")
    @worker.user_apps.first.update!(sessions: {})
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 1) }
    assert_empty Log.where(action: "patient.read")
  end

  test "another order cannot reuse a copied grant even with identical buyer, subject, location and assignment" do
    decide(1, 1)
    @source.record(2).update!(settings: @source.record(1).settings)
    assert_raises(Patients::Denied) { @reader.read!(2, **round_for(2), type: 1) }
    assert_raises(Patients::Denied) { @buyer.review(2) }
    assert_equal "DEMO-1111", @reader.read!(1, **round_for(1), type: 1)
  end

  test "a new order scope after a location change requires reauthorization even if changed back" do
    decide(1, 2)
    ticket = @buyer.review(1)[:ticket]
    @source.facts[1] = after = @fact.with(location_revision: 2)
    data = Access.requirements(after, required: [ 2 ], to_view: [ 2 ])
    assert @source.replace_materials!(@source.lock_current!(1), data)
    assert_equal [ 2 ], @buyer.review(1)[:pending]
    assert_raises(Patients::Conflict) { @buyer.decide!(1, type: 2, allow: true, ticket: ticket) }
    assert_raises(Patients::Denied) { @reader.read!(1, **round_for(1), type: 2) }
    decide(1, 2)
    assert_equal "DEMO-2222", @reader.read!(1, **round_for(1), type: 2)
  end

  private

  def round_for(id)
    fact = @source.lock_current!(id)
    { attempt: fact.attempt_no, version: fact.version }
  end

  def taker(user)
    Taker.create!(area: @area, user: user, name: user.nickname, nickname: user.nickname, phone: "1350000000#{Taker.count}", status: 1)
  end

  def session(user)
    identity = UserApp.create!(app: @app, user: user, openid: "access-#{user.id}")
    Patients::Session.new(app: @app, token: MiniProgramSession.issue!(identity)[:token])
  end

  def decide(id, type, allow = true)
    @buyer.decide!(id, type: type, allow: allow, ticket: @buyer.review(id)[:ticket])
  end

  def correct(version, value)
    @registry.update!(@patient[:id], version: version, values: { id_number: value })
  end
end
