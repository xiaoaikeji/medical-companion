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

  test "skill results fill empty space and recover from removed pages" do
    get admins_skills_path
    assert_select "main .container-xl.flex-fill section.card.flex-fill .empty-title", text: "暂无技能或资质"
    assert_select "form.list-search input[name=q]"
    assert_select "table, .pagination", count: 0
    skills = 21.times.map { |i| Skill.create!(kind: 1, name: "院内引导#{i}", sort: i) }
    get admins_skills_path(kind: 1, state: "active", q: "院内", page: 99)
    assert_select ".pagination [aria-current=page]", text: "2"
    assert_select "td.list-name-wide a.text-truncate-2", text: skills.last.name
    assert_select "section.card.flex-fill", count: 0
    assert_select "a[href=?]", edit_admins_skill_path(skills.last, kind: 1, state: "active", q: "院内", page: 2)
    get admins_skills_path(q: "未开通")
    assert_select "section.card.flex-fill .empty-title", text: "暂无符合条件的技能或资质"
    get admins_skill_path(skills.first)
    assert_select "main .container-xl > section.card.mb-3", count: 2
    assert_select "main .container-xl > section.card.flex-fill", count: 1
    assert_select "section.card.flex-fill > .card-header .card-title", text: "关联服务"
    assert_select "section.card.flex-fill .card-body", count: 0
    assert_select "section.card.flex-fill .empty-title", text: "暂无关联服务"
  end

  test "new and edit separate skill fields, requirements and actions in the same form" do
    row = Skill.create!(kind: 2, name: "急救员证", sort: 3)
    [ new_admins_skill_path(kind: 2), edit_admins_skill_path(row) ].each do |path|
      get path
      assert_response :success
      assert_select "form[data-admin-form].d-flex.flex-column.gap-3", count: 1 do
        assert_select "section.card", count: 2
        assert_select "section.card:first-of-type #skill_name"
        assert_select "section.card:last-of-type #skill_review_required"
        assert_select "section.card .card-header.border-top", count: 0
        assert_select "div.card > .card-body button[type=submit]", count: 1
      end
    end
  end

  test "skill form keeps the stored type and identifies invalid fields without discarding changes" do
    row = Skill.create!(kind: 2, name: "急救员证", sort: 3)
    get new_admins_skill_path(kind: 2)
    assert_select "select#skill_kind option[value='2'][selected]"
    get edit_admins_skill_path(row)
    assert_select "label[for=skill_kind]", text: "类型"
    assert_select ".user-select-none[title=资质] > input#skill_kind.form-control.pe-none[disabled][value=资质]:not([name]):not([readonly])"
    assert_select "input[name='skill[kind]']", count: 1
    assert_select "input[name='skill[kind]'][type=hidden][value='2']"
    post admins_skills_path, params: { skill: @fields.merge(note: "保留草稿") }
    assert_response :unprocessable_content
    assert_select ".alert", text: /名称在同一类型中已存在/
    assert_select "#name-error", text: /同一类型/
    assert_select "#skill_note[value=保留草稿]"
    patch admins_skill_path(row), params: { skill: @fields.merge(revision: row.revision, sort: 2_147_483_648, note: "等待核对") }
    assert_response :unprocessable_content
    assert_select ".alert", text: /排序必须是 -2147483648 至 2147483647 之间的整数/
    assert_select "#sort-error", text: /必须是/
    assert_select "#skill_sort[value='2147483648']"
    assert_select "#skill_note[value=等待核对]"
    assert_equal 3, row.reload.sort
  end

  test "skill detail retains the service list origin and separates both page numbers" do
    row = Skill.create!(kind: 1, name: "住院陪护")
    category = Category.create!(name: "院内陪护", kind: "service")
    service = Service.create!(name: "住院期间陪护", category: category, price: 100, enabled: false, duration: 60, location_type: "home")
    ServiceSkill.replace!(service, [ [ row.id ] ])
    filters = { q: "住院", category_id: category.id, page: 2, state: "paused" }
    source = { service_id: service.id, service_list: filters }
    get admins_service_path(service, filters)
    assert_select "a[href=?]", admins_skill_path(row, source), text: row.name
    assert_select ".admin-detail-field dd .badge.bg-secondary-lt", text: "暂停服务"
    get new_admins_service_path
    assert_select "#service_category_id option[value='']", count: 1, text: "请选择服务分类"
    get admins_skill_path(row, source)
    assert_select ".list-group-item .badge.bg-secondary-lt", text: "暂停服务"
    assert_select "main .container-xl > section.card.mb-3", count: 2
    assert_select "main .container-xl > section.card:last-of-type .list-group-item", count: 1
    assert_select "section.card.flex-fill", count: 0
    assert_select "a[href=?]", admins_service_path(service, filters), text: "返回服务详情"
    assert_select "a[href=?]", edit_admins_skill_path(row, source), text: "编辑"
    get edit_admins_skill_path(row, source)
    assert_select "a[href=?]", admins_skill_path(row, source), text: "取消"
    get admins_skill_path(row, kind: 1, page: 2, related: 98)
    assert_select ".list-group-item a[href=?]", admins_service_path(service, kind: 1, page: 2, skill_id: row.id, related: 1)
    assert_select "a[href=?]", admins_skills_path(kind: 1, page: 2), text: "返回列表"
  end

  test "directory permissions filters stale forms and change history" do
    get new_admins_skill_path
    assert_response :success
    assert_select "input[name='skill[reason]']", count: 0
    assert_select ".card-header #skill_enabled", count: 0
    assert_select ".card-body #skill_enabled[role=radiogroup] input[type=radio]", count: 2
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
    assert_select ".admin-detail-field dt", text: "类型"
    assert_select ".admin-detail-field dd", text: "资质"
    get edit_admins_skill_path(row)
    assert_response :success
    assert_select ".card-header #skill_enabled", count: 0
    assert_select ".card-body #skill_enabled[role=radiogroup] input[type=radio]", count: 2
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

  test "list status preserves fields, checks revision and permissions, and returns to its filters" do
    row = Skill.create!(kind: 2, name: "急救员证", sort: 8, note: "留存备注", rules: { "proof_required" => true })
    original = row.attributes.except("updated_at", "enabled")
    context = { kind: "2", q: "急救", state: "active", page: "2" }
    get admins_skills_path(kind: 2, q: "急救")
    assert_select ".marketing-status .badge", text: "启用"
    assert_equal %w[详情 编辑 停用], css_select(".marketing-actions .btn").map { |btn| btn.text.strip }
    assert_select ".marketing-actions .btn svg", count: 3
    assert_select ".marketing-actions button[type=submit]", text: "停用"
    url = status_admins_skill_path(row, context)
    input = { enabled: "0", revision: row.revision, kind: "1", name: "改名", note: "误改", proof_required: "0" }
    assert_difference("Log.where(action: 'skill.save').count") { patch url, params: { skill: input } }
    assert_redirected_to admins_skills_path(context)
    assert_not row.reload.enabled?
    assert_equal original, row.attributes.except("updated_at", "enabled")
    details = Log.find_by!(target_id: row.id, action: "skill.save").details
    assert_equal [ true, false ], %w[before after].map { |side| details.dig(side, "enabled") }
    assert_not details.key?("reason")
    get admins_skills_path(state: "disabled")
    assert_select ".marketing-status .badge", text: "停用"
    assert_equal %w[详情 编辑 启用], css_select(".marketing-actions .btn").map { |btn| btn.text.strip }
    assert_no_difference("Log.count") do
      patch url, params: { skill: input.merge(enabled: "1") }
      assert flash[:alert].present?
      patch url, params: { skill: input.merge(revision: row.revision) }
      patch url, params: { skill: input.merge(revision: row.revision, enabled: "bad") }
    end
    assert_not row.reload.enabled?
    patch url, params: { skill: { enabled: "1", revision: row.revision } }
    assert row.reload.enabled?
    sign_in create_authorized_admin!(username: "support", role: "customer_service")
    get admins_skills_path
    assert_equal [ "详情" ], css_select(".marketing-actions .btn").map { |btn| btn.text.strip }
    assert_select ".marketing-actions form", count: 0
    patch url, params: { skill: { enabled: "0", revision: row.revision } }
    assert_response :forbidden
    assert row.reload.enabled?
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
    get admins_skills_path
    assert_select "button[data-bs-target=?]", "#disable_skill_#{a.id}", text: "停用"
    assert_select "#disable_skill_#{a.id}", text: /已关联 1 个服务/
    input = { enabled: "0", revision: a.revision }
    patch status_admins_skill_path(a), params: { skill: input }
    assert flash[:alert].present?
    assert a.reload.enabled?
    patch status_admins_skill_path(a), params: { skill: input.merge(linked_count: "1") }
    assert_not a.reload.enabled?
    assert_equal groups, s.reload.requirements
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
