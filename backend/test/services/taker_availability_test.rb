require "test_helper"

class TakerAvailabilityTest < ActiveSupport::TestCase
  setup do
    @now = Time.zone.local(2026, 12, 23, 8, 30)
    @at = @now.change(hour: 11)
    @place = Area.create!(name: "嘉兴", fullname: "嘉兴市", src: "jx", src_id: 1, enabled: true)
    @east = Hospital.create!(area: @place, name: "第一医院东院区", address: "东街", enabled: true)
    @west = Hospital.create!(area: @place, name: "第一医院西院区", address: "西街", enabled: true)
    @setting = Setting.create!(key: "booking", settings: { max_days: 7, hospital_enabled: true })
    @account = User.create!(nickname: "小周", platform: "wechat")
    @buyer = User.create!(nickname: "秋水", platform: "wechat")
    @taker = Taker.create!(area: @place, user: @account, name: "周岚", nickname: "小周", phone: "13900001111", status: 1)
    @group = Category.create!(name: "门诊服务", kind: "service")
    @service = service("全程陪诊")
    @a, @b, @c = %w[英语 日语 陪诊].map { |name| Skill.create!(kind: 1, enabled: true, name: name) }
    @ability = @taker.taker_skills.create!(skill: @a, status: 1)
    @taker.taker_skills.create!(skill: @c, status: 1)
    @full = { "start" => "00:00", "end" => "24:00" }
    @weekly = (1..7).to_h { |n| [ n.to_s, [ @full ] ] }
    schedule
  end

  test "a new project follows current groups, specified ability, whole-service expiry and platform restrictions" do
    @service = service("外语陪诊")
    ServiceSkill.replace!(@service, [ [ @a.id, @b.id ], [ @c.id ] ])
    @service.update!(rules: @service.rules.merge("no_skill_required" => false, "manual_approval_required" => true))
    denied("缺少专项授权")
    @taker.update!(audit: { approved_service_ids: [ @service.id ] })
    assert check
    denied("指定能力", selected: [ @b.id ])
    @ability.update!(expires_at: @at + 1.hour, details: { renewal: { status: "pending" } })
    assert check
    denied("有效期", at: @at + 1.second)
    @taker.taker_skills.create!(skill: @b, status: 1)
    assert check(at: @at + 1.second)
    denied("有效期", at: @at + 1.second, selected: [ @a.id ])
    @a.update!(enabled: false)
    assert check
    denied("指定", selected: [ @a.id ])
    @taker.update!(profile: @taker.profile.merge(preferences: { excluded_service_ids: [ @service.id ] }))
    denied("本人已关闭")
    @taker.update!(audit: @taker.audit.merge(blocked_service_ids: [ @service.id ]))
    denied("平台已限制")
    @taker.update!(profile: @taker.profile.except("preferences"))
    denied("平台已限制")
    @taker.update!(audit: { approved_service_ids: [ @service.id ] })
    @c.update!(enabled: false)
    denied("技能和资质")
  end

  test "no additional requirements still respects buyer, user, global rest, territory and service state" do
    assert check
    denied("下单用户与服务人员是同一人", buyer: @account.id)
    @account.update!(status: "disabled")
    denied("账号")
    @account.update!(status: "active")
    @taker.update!(status: 4)
    denied("休息中")
    @taker.update!(status: 3)
    denied("停用")
    @taker.update!(status: 1, user: nil)
    denied("绑定")
    sub = Area.create!(parent: @place, name: "南湖", fullname: "南湖区", src: "jx", src_id: 2)
    @taker.update!(user: @account, profile: @taker.profile.merge(area_ids: [ sub.id ]))
    denied("服务范围")
    @east.update!(area: sub)
    assert check
    @service.update!(rules: @service.rules.merge("sale_closed" => true))
    denied("停售")
    assert check(redemption: true)
    @service.update!(enabled: false)
    denied("暂停", redemption: true)
  end

  test "cross midnight needs both dates, contiguous slots and the project in every segment" do
    @at = @at.change(hour: 22)
    @service.update!(duration: 240)
    dates = { "2026-12-23" => [ @full.merge("start" => "22:00") ] }
    @weekly.clear
    schedule(dates)
    denied("未设置排班")
    dates["2026-12-24"] = []
    schedule(dates)
    denied("当天休息")
    next_day = [ @full.merge("end" => "01:00"), { "start" => "01:00", "end" => "02:00", "service_ids" => [ @service.id + 1 ] } ]
    dates["2026-12-24"] = next_day
    schedule(dates)
    denied("不含该项目")
    next_day.last["service_ids"] = [ @service.id ]
    schedule(dates)
    assert check
    denied("连续覆盖", at: @at + 1.minute)
    next_day.last["start"] = "01:01"
    schedule(dates)
    denied("连续覆盖")
  end

  test "both neighbors respect exact gaps, confirmed campus only and live settings" do
    before = order(1, @at - 70.minutes, @at - 10.minutes)
    after = order(2, @at + 90.minutes, @at + 120.minutes, campus: @west.id)
    @orders = [ before, after ]
    assert check
    denied("上一单", at: @at - 1.second)
    denied("下一单", at: @at + 1.second)
    before[:confirmed_hospital_id] = nil
    denied("上一单")
    before[:confirmed_hospital_id] = @west.id
    denied("上一单")
    @setting.update!(settings: @setting.settings.merge(other_site_minutes: 10, same_site_minutes: 6))
    assert check
    before[:confirmed_hospital_id] = @east.id
    assert check(at: @at - 4.minutes)
    denied("上一单", at: @at - 5.minutes)
  end

  test "one calendar across apps, pending payment, release, invitations, extensions, patient and own order" do
    earlier = order(1, @at - 80.minutes, @at - 30.minutes)
    later = order(1, @at - 30.minutes, @at + 5.minutes).merge(state: :extended)
    @orders = [ earlier.merge(app_id: 1), later.merge(app_id: 2) ]
    denied("已有服务")
    assert check(exclude: 1)
    @orders = [ earlier.merge(extended_until: @at - 5.minutes, state: :serving) ]
    denied("上一单")
    %i[held payment_unknown invited accepted serving].each do |state|
      @orders = [ order(2, @at, @at + 1.hour).merge(state: state, app_id: 2, expires_at: @now - 1.hour) ]
      assert_raises(Catalog::Error) { check }
    end
    %i[closed cancelled completed released coordinating].each do |state|
      @orders.first[:state] = state
      assert check
    end
    @orders.first.merge!(state: :accepted, taker_id: @taker.id + 1, patient_id: 7, requires_presence: true)
    assert check
    denied("同时到场", patient: 7)
    assert check(patient: 7, at: @at + 1.hour)
    @orders.first[:requires_presence] = false
    assert check(patient: 7)
  end

  test "unexpected booking facts are not free time and actual early starts occupy the same calendar" do
    @orders = [ order(1, @at + 2.hours, @at + 3.hours).merge(actual_start_at: @at + 30.minutes) ]
    denied("已有服务")
    @orders.first[:state] = "accepted"
    denied("预约状态")
    @orders.first.merge!(state: :invited, end_at: nil)
    denied("预约起止")
  end

  test "long recurring schedules still check exceptions after several full weeks" do
    @service.update!(duration: 100_000_000)
    assert check
    key = (@at.to_date + 28).iso8601
    schedule({ key => [] })
    denied("当天休息")
    schedule({ key => [ @full ], (@at.to_date + 36).iso8601 => [] })
    denied("当天休息")
  end

  test "leave takes effect immediately but withdrawal and exact edges allow a new appointment" do
    %w[pending approved rejected withdrawn].each do |status|
      schedule({}, [ { status: status, start_at: (@at + 30.minutes).iso8601, end_at: (@at + 2.hours).iso8601 } ])
      if status.in?(%w[pending approved])
        denied("请假")
      else
        assert check
      end
      assert check(at: @at - 30.minutes)
      assert check(at: @at + 2.hours)
    end
  end

  test "daily ranges use minutes including exact edges, and the final opening date counts from tomorrow" do
    @service.update!(rules: @service.rules.merge("advance_booking" => 30))
    denied("过早", at: @now + 29.minutes)
    assert check(at: @now + 30.minutes)
    assert check(at: @at + 7.days)
    denied("最远", at: @at + 8.days)
    result = TakerAvailability.for_day(taker: @taker, service: @service, date: @now.to_date, now: @now, hospital_id: @east.id,
      orders: [ order(2, @at, @at + 1.hour) ])
    assert_equal [ [ 540, 590 ], [ 730, 1439 ] ], result.ranges
    @setting.update!(settings: { hospital_enabled: true })
    denied("最远")
  end

  private

  def service(name)
    Service.create!(name: name, price: 8000, duration: 60, category: @group, location_type: "hospital",
      enabled: true, rules: { "requires_presence" => true, "no_skill_required" => true })
  end

  def schedule(dates = {}, leaves = [])
    @taker.update!(profile: { schedule: { weekly: @weekly, dates: dates, leaves: leaves } })
  end

  def order(id, start, finish, campus: @east.id)
    { order_id: id, taker_id: @taker.id, confirmed_hospital_id: campus, state: :accepted, start_at: start, end_at: finish }
  end

  def check(at: @at, selected: [], buyer: @buyer.id, exclude: nil, patient: nil, redemption: false)
    ServiceBooking.check!(service: @service, at: at, now: @now, hospital_id: @east.id, selected_skill_ids: selected,
      redemption: redemption, staff: { taker_id: @taker.id, buyer_id: buyer, orders: @orders || [],
        exclude_order_id: exclude, patient_id: patient })
  end

  def denied(message, **args)
    assert_includes assert_raises(Catalog::Error) { check(**args) }.message, message
  end
end
