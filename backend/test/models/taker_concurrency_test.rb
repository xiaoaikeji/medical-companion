require "test_helper"
require "timeout"

class TakerConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @one, @two = Array.new(2) { create_authorized_admin!(username: "staff_#{SecureRandom.hex(5)}", role: "operator") }
    @area = Area.create!(name: "泉州", fullname: "泉州市", src: SecureRandom.hex, src_id: 1)
    @input = { name: "叶岚", nickname: "小岚", phone: "13700003845",
      area_id: @area.id.to_s, range_parent: @area.id.to_s, area_ids: [ "" ] }
  end

  teardown do
    Log.where(category: "personnel", actor_id: [ @one.id, @two.id ]).delete_all
    Taker.where(area_id: @area.id).delete_all
    Area.where(id: @area.id).delete_all
    Setting.where(key: [ @one, @two ].map { |actor| "admin_user_access:#{actor.id}" }).delete_all
    Admin.where(id: [ @one.id, @two.id ]).delete_all
  end

  test "the same form racing on two connections creates one record and one log" do
    data = @input.merge(token: TakerChange.new(@one, Taker.new).token)
    submit = -> { TakerChange.new(@one, Taker.new).save!(data) }
    assert_difference([ "Log.count", "Taker.count" ]) do
      race(submit) { assert_raises(TakerChange::Conflict, &submit) }
    end
  end

  test "a waiting editor must check the revision after acquiring the row" do
    row = Taker.create!(area: @area, **@input.slice(:name, :nickname, :phone))
    a = TakerChange.new(@one, row)
    b = TakerChange.new(@two, Taker.find(row.id))
    stale = @input.merge(token: b.token, note: "后到")
    assert_difference("Log.count") do
      race(-> { a.save!(@input.merge(token: a.token, note: "先到")) }) do
        assert_raises(TakerChange::Conflict) { b.save!(stale) }
      end
    end
    assert_equal "先到", row.reload.note
  end

  test "an in-flight save cannot use a cached grant after revocation" do
    actor = @one
    grant = Setting.find_by!(key: "admin_user_access:#{actor.id}")
    change = TakerChange.new(actor, Taker.new)
    data = @input.merge(token: change.token)
    assert_no_difference([ "Log.count", "Taker.count" ]) do
      race(-> { grant.update!(settings: grant.settings.merge("app_ids" => [])) }) do
        ApplicationRecord.cache do
          assert Admins::UserAccess.new(actor).global?
          assert_raises(TakerChange::Denied) { change.save!(data) }
        end
      end
    end
  end

  test "two profiles competing for one account serialize and cannot overwrite the first binding" do
    account = User.create!(platform: "wechat")
    left, right = Array.new(2) { Taker.create!(area: @area, **@input.slice(:name, :nickname, :phone)) }
    a = TakerBinding.new(@one, left)
    b = TakerBinding.new(@two, right)
    form = { account_id: account.id, verified: "1" }
    second = form.merge(token: b.confirmation(account))
    assert_difference("Log.where(action: 'taker.bind').count") do
      race(-> { a.bind!(form.merge(token: a.confirmation(account))) }) do
        assert_raises(TakerChange::Conflict) { b.bind!(second) }
      end
    end
    assert_equal account.id, left.reload.user_id
    assert_nil right.reload.user_id
  ensure
    Taker.where(area_id: @area.id).delete_all
    account&.destroy!
  end

  test "concurrent decisions produce only one result and a single audit history entry" do
    row = Taker.create!(area: @area, **@input.slice(:name, :nickname, :phone))
    skill = Skill.create!(name: "陪同#{SecureRandom.hex}", kind: 1, enabled: true, rules: { review_required: true })
    item = row.taker_skills.create!(skill: skill)
    a = TakerQualification.new(@one, row, item)
    b = TakerQualification.new(@two, Taker.find(row.id), TakerSkill.find(item.id))
    stale = { decision: "reject", reason: "资料不全", token: b.token }
    assert_difference("Log.count") do
      race(-> { a.review!(decision: "approve", token: a.token, verified: "1") }) do
        assert_raises(TakerChange::Conflict) { b.review!(stale) }
      end
    end
    assert_equal 1, item.reload.status
    assert_equal @one.id, item.history.sole.fetch("reviewer_id")
  ensure
    item&.destroy!
    skill&.destroy!
  end

  test "two administrators admitting and declining the same application serialize" do
    row = Taker.create!(area: @area, **@input.slice(:name, :nickname, :phone))
    skill = Skill.create!(name: "服务#{SecureRandom.hex}", kind: 1, enabled: true)
    item = row.taker_skills.create!(skill: skill, status: 1)
    first = TakerDecision.new(@one, row)
    second = TakerDecision.new(@two, Taker.find(row.id))
    review = TakerReview.new(row, Admins::UserAccess.new(@one))
    good = first.token("admit", review)
    bad = second.token("decline", review)
    assert_difference("Log.count") do
      race(-> { first.apply!(decision: "admit", verified: "1", token: good) }) do
        assert_raises(TakerChange::Conflict) { second.apply!(decision: "decline", reason: "补交资料", token: bad) }
      end
    end
    assert_equal 4, row.reload.status
    assert_equal @one.id, row.audit.fetch("reviewer_id")
    change = TakerDecision.new(@two, Taker.find(row.id))
    old = change.token("suspend", TakerReview.new(row, Admins::UserAccess.new(@two)))
    grant = Setting.find_by!(key: "admin_user_access:#{@two.id}")
    assert_no_difference("Log.count") do
      race(-> { grant.update!(settings: grant.settings.merge("user_ids" => [])) }) do
        assert_raises(TakerChange::Denied) { change.apply!(decision: "suspend", reason: "暂停", token: old) }
      end
    end
    assert_equal 4, row.reload.status
  ensure
    item&.destroy!
    skill&.destroy!
  end

  test "a project decision racing with a restriction must be reviewed again" do
    row = Taker.create!(area: @area, status: 4, **@input.slice(:name, :nickname, :phone))
    category = Category.create!(name: "门诊#{SecureRandom.hex}", kind: "service")
    service = Service.create!(category: category, name: "陪同", duration: 60, price: 5000, location_type: "hospital",
      enabled: true, rules: { requires_presence: true, no_skill_required: true, manual_approval_required: true })
    left = TakerProjectChange.new(@one, row)
    right = TakerProjectChange.new(@two, Taker.find(row.id))
    review = TakerReview.new(row, Admins::UserAccess.new(@one))
    grant = { operation: "grant", service_id: service.id, reason: "复核通过", token: right.token("grant", service, review) }
    block = { operation: "block", service_id: service.id, reason: "暂停", token: left.token("block", service, review) }
    assert_difference("Log.count") do
      race(-> { left.apply!(block) }) do
        assert_raises(TakerChange::Conflict) { right.apply!(grant) }
      end
    end
    assert row.reload.blocked?(service.id)
    refute row.approved?(service.id)
  ensure
    Service.where(id: service.id).delete_all if service
    Category.where(id: category.id).delete_all if category
  end

  test "two editors of the same day cannot overwrite a committed shift" do
    row = Taker.create!(area: @area, status: 4, **@input.slice(:name, :nickname, :phone))
    first = TakerScheduleChange.new(@one, row)
    second = TakerScheduleChange.new(@two, Taker.find(row.id))
    ticket = second.token("2")
    assert_difference("Log.count") do
      race(-> { first.apply!(key: "2", token: first.token("2"), mode: "rest", rows: []) }) do
        assert_raises(TakerChange::Conflict) do
          second.apply_batch!(key: "2", token: ticket, changes: { "2" => { "mode" => "rest" }, "3" => { "mode" => "rest" } })
        end
      end
    end
    assert_equal({ "2" => [] }, row.reload.schedule["weekly"])
    assert_equal 4, row.status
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
