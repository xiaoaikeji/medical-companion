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
