require "test_helper"

class SkillDirectoryTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = create_authorized_admin!(username: "operator", role: "operator")
    sign_in @admin
    @fields = { kind: "2", name: "急救员证", enabled: "1", sort: "1", revision: "",
      review_required: "1", proof_required: "1", expiry_required: "1" }
    App.create!(provider: "wechat", status: "active", appid: "care", appsecret: SecureRandom.hex)
  end

  test "directory permissions filters stale forms and change history" do
    get new_admins_skill_path
    assert_response :success
    assert_select "input[name='skill[reason]']", count: 0
    assert_no_difference("Skill.count") { post admins_skills_path, params: { skill: @fields.merge(name: "") } }
    assert_response :unprocessable_content
    assert_difference("Skill.count") { post admins_skills_path, params: { skill: @fields } }
    row = Skill.last
    log = Log.where(action: "skill.save", target_type: "Skill", target_id: row.id).sole
    assert_not log.details.key?("reason")
    assert_equal "[FILTERED]", log.details.dig("after", "name")
    assert_equal @admin.id, log.actor_id
    get admins_skills_path(kind: 1)
    assert_select "tbody tr", count: 0
    get admins_skills_path(kind: 2, q: "急救")
    assert_select "tbody tr", count: 1
    get admins_skill_path(row, q: "急救")
    assert_response :success
    get edit_admins_skill_path(row)
    assert_response :success
    update = @fields.merge(revision: row.revision)
    patch admins_skill_path(row), params: { skill: update.merge(kind: "1") }
    assert_response :unprocessable_content
    patch admins_skill_path(row), params: { skill: update.merge(enabled: "0") }
    assert_response :see_other
    patch admins_skill_path(row), params: { skill: update }
    assert_response :unprocessable_content
    assert_not row.reload.enabled?
    support = create_authorized_admin!(username: "support", role: "customer_service")
    sign_in support
    get admins_skill_path(row)
    assert_response :success
    assert_select "a[href=?]", edit_admins_skill_path(row), count: 0
    patch admins_skill_path(row), params: { skill: update.merge(revision: row.revision) }
    assert_response :forbidden
    assert_not row.reload.enabled?
  end

  test "disabled choices cannot replace an explicit selection and proof covers overtime" do
    a, b = %w[行走辅助 轮椅协助].map { |name| Skill.create!(name: name, kind: 1) }
    c = Skill.create!(name: "资质", kind: 2, rules: { "expiry_required" => true })
    raw = { "1" => { "1" => [ a.id.to_s, b.id.to_s ], "2" => [ c.id.to_s ] } }
    assert_equal [ [ a.id, b.id, c.id ] ], ServiceSkill.parse({ "1" => raw["1"].merge("either" => "1") })
    groups = ServiceSkill.parse(raw)
    assert_equal [ [ a.id, b.id ], [ c.id ] ], groups
    category = Category.create!(name: "到家", kind: "service")
    city = Area.create!(src: "local", src_id: 9111, fullname: "杭州市", name: "杭州", enabled: true)
    Setting.create!(key: "booking", settings: { "max_days" => 7 })
    s = Service.create!(name: "陪同", category: category, price: 100, enabled: false, duration: 60, location_type: "home",
      rules: { "requires_presence" => true, "manual_approval_required" => true, "overtime" => { "unit_minutes" => 30, "unit_cents" => 100 } })
    ServiceSkill.replace!(s, groups)
    s.update!(enabled: true)
    a.update!(enabled: false)
    assert_raises(Catalog::Error) { ServiceSkill.parse(raw) }
    assert_equal groups, ServiceSkill.parse(raw, prior: groups)
    get admins_skill_path(a)
    assert_select "a", text: "陪同"
    time = 1.day.from_now
    staff = { skill_ids: [ b.id, c.id ], available: true, approved: [ s.code ], expires: { c.id => time + 60.minutes } }
    slot = { service: s, at: time, staff: staff, area_id: city.id, address: "西湖" }
    assert ServiceBooking.check!(**slot)
    assert_raises(Catalog::Error) { ServiceBooking.check!(**slot, selected_skill_ids: [ a.id ]) }
    assert_raises(Catalog::Error) { ServiceBooking.check!(**slot, overtime_units: 1) }
    assert_raises(Catalog::Error) { ServiceBooking.check!(**slot, staff: staff.merge(approved: [])) }
    b.update!(enabled: false)
    assert_raises(Catalog::Error) { ServiceBooking.check!(**slot) }
    assert_equal groups, s.reload.requirements
  end
end
