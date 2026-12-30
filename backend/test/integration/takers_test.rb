require "test_helper"

class TakersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = create_authorized_admin!(username: "editor", role: "operator")
    sign_in @admin
    @user = User.create!(platform: "wechat", nickname: "清风")
    @city = area("泉州市", 1, nil, true)
    @district = area("丰泽区", 2, @city)
    @street = area("泉秀街道", 3, @district)
    @other = area("厦门市", 4)
    @local = area("思明区", 5, @other, true)
    @row = Taker.create!(area: @city, user: @user, name: "林舒雅", phone: "13900006237", nickname: "小雅",
      status: 4, note: "仅内部使用", profile: { area_ids: [ @district.id ], preferences: { excluded_service_ids: [ 9 ] } },
      audit: { reason: "审核意见原文" })
    @attrs = { name: "陈佳", nickname: "佳佳", area_id: @city.id.to_s, range_parent: @city.id.to_s, phone: @row.phone,
      area_ids: [ "", @district.id.to_s ], note: "联络安排", years: "3", tags: "福州话、闽南语", intro: "熟悉门诊" }
  end

  test "the same personnel fields show when a display name is required and keep compact rows readable" do
    get new_admins_taker_path
    assert_select "#taker_nickname[placeholder='留空自动生成']:not([required])"
    form = "form[data-admin-form].d-flex.flex-column.gap-3"
    titles = %w[基本信息 服务地区 个人资料]
    assert_equal titles, css_select("#{form} > section.card > .card-header .card-title").map(&:text)
    assert_select "#{form} > div.card [data-admin-submit]", count: 1
    fields = css_select("#{form} [name^='taker[']").map { |field| field["name"] }
    assert_includes fields, "taker[name]"
    get edit_admins_taker_path(@row)
    assert_select "#taker_nickname[required][placeholder='填写对外昵称']"
    assert_equal titles, css_select("#{form} > section.card > .card-header .card-title").map(&:text)
    assert_select "#{form} > div.card [data-admin-submit]", count: 1
    assert_equal fields, css_select("#{form} [name^='taker[']").map { |field| field["name"] }
    get admins_takers_path
    assert_select ".list-name-wide a", text: @row.name
    assert_select ".marketing-summary.flex-wrap", text: "139****6237"
    assert_select "th", text: "对外昵称"
    assert_select "td[data-label='对外昵称']", text: /小雅/
  end

  test "personnel status stays in the header and notes span the row on both forms" do
    { new_admins_taker_path => "待审核", edit_admins_taker_path(@row) => "休息中" }.each do |path, status|
      get path
      assert_select "form[data-admin-form] > section.card:first-of-type" do
        assert_select ".card-header .badge", text: status, count: 1
        assert_select ".card-header button[aria-label='查看人员状态说明'][type=button]"
        assert_select ".card-body .badge", count: 0
        assert_select "label[for=taker_nickname]", text: "对外昵称"
        assert_select ".card-body .row > .col-md-6", count: 4
        assert_select ".card-body .row > .col-12:not(.col-md-6) > textarea#taker_note"
      end
    end
  end

  test "offline recruitment protects identity, status and review fields, deduplicating forms only" do
    get new_admins_taker_path
    assert_response :success
    data = @attrs.merge(token: token, nickname: "", user_id: @user.id, status: 1, recommend: true, audit: { reviewer_id: 9 })
    assert_difference("Taker.count") { post admins_takers_path, params: { taker: data } }
    row = Taker.last
    assert_redirected_to admins_taker_path(row)
    assert_equal [ nil, 0, false, {}, nil ], row.attributes.values_at("user_id", "status", "recommend", "audit", "applied_at")
    assert_predicate row.nickname, :present?
    refute_includes row.nickname, row.name
    assert_equal [ 3, %w[福州话 闽南语], [ @district.id ] ], row.profile.values_at("years", "tags", "area_ids")
    assert_equal 2, Taker.live.where(phone: @row.phone).count
    log = Log.where(action: "taker.create").sole
    assert_equal [ row.id, @admin.id ], [ log.target_id, log.actor_id ]
    [ row.name, row.phone, row.note, row.nickname, row.profile["intro"] ].each { |value| refute_includes log.details.to_json, value }
    assert_no_difference([ "Taker.count", "Log.count" ]) { post admins_takers_path, params: { taker: data } }
    assert_response :conflict
    get admins_takers_path(q: row.phone, binding: "unbound", status: "0")
    assert_select "tbody tr", count: 1
    assert_select "td", text: "139****6237"
    get admins_takers_path(date_range: "2026-02-30")
    assert_response :unprocessable_content
    assert_select "tbody", count: 0
  end

  test "coverage uses the complete path independently of entry switches, with no implicit city coverage" do
    assert_equal @city, @district.covered_by
    assert_equal @row, Taker.covering(@street).sole
    assert_equal @row, Taker.covering(@district).sole
    assert_empty Taker.covering(@city)
    assert_empty Taker.covering(@local)
    get admins_area_options_path(below: @city.id), as: :json
    assert_equal [ @district.id, @street.id ], response.parsed_body.map { |option| option["value"].to_i }
    get admins_takers_path(area_id: @district.id, binding: "bound")
    assert_select "tbody tr", count: 1
    get admins_takers_path(area_id: @city.id)
    assert_select "table", count: 0
    get admins_takers_path(area_id: @city.id, basis: "main")
    assert_select "tbody tr", count: 1
    @row.update!(profile: { area_ids: [] })
    assert_equal @row, Taker.covering(@city).sole
    assert_equal @row, Taker.covering(@street).sole
    assert_empty Taker.covering(@other)
  end

  test "reject omitted, malformed, same-node, foreign and stale child scopes without widening" do
    get edit_admins_taker_path(@row)
    data = @attrs.merge(token: token, area_id: @other.id.to_s, range_parent: @other.id.to_s)
    [ nil, "wrong", [ "bad" ], [ "9999999" ], [ @other.id ], [ @district.id ] ].each do |bad|
      assert_no_difference("Log.count") { patch admins_taker_path(@row), params: { taker: data.merge(area_ids: bad) } }
      assert_response :unprocessable_content
      assert_equal [ @city.id, [ @district.id ] ], [ @row.reload.area_id, @row.area_ids ]
      assert_select "#taker_token[value=?]", data[:token]
    end
    patch admins_taker_path(@row), params: { taker: data.merge(area_ids: [ "" ], range_parent: @city.id.to_s) }
    assert_response :unprocessable_content
    patch admins_taker_path(@row), params: { taker: data.merge(area_ids: [ @local.id ], status: 1, user_id: "", audit: {}) }
    assert_response :see_other
    assert_equal [ @local.id ], @row.reload.area_ids
    assert_equal [ 9 ], @row.profile.dig("preferences", "excluded_service_ids")
    assert_equal [ @other.id, 4, @user.id, "审核意见原文" ], [ @row.area_id, @row.status, @row.user_id, @row.audit["reason"] ]
    assert_equal @row, Taker.covering(@local).sole
    patch admins_taker_path(@row), params: { taker: data.merge(area_ids: [ "" ]) }
    assert_response :conflict
    assert_equal [ @local.id ], @row.reload.area_ids
    get edit_admins_taker_path(@row)
    patch admins_taker_path(@row), params: { taker: data.merge(area_ids: [ "" ], token: token) }
    assert_response :see_other
    assert_empty @row.reload.area_ids
  end

  test "linked user actions stay together and long skill lists can be expanded" do
    %w[门诊引导 报告代取 轮椅协助 复诊陪同].each do |name|
      @row.taker_skills.create!(skill: Skill.create!(name: name, kind: 1, enabled: true), status: 0)
    end
    get admins_user_path(@user, page: 2)
    assert_response :ok
    assert_select ".page-header .flex-nowrap > .btn:not(.btn-sm)", count: 2
    assert_select ".card-header .d-flex.gap-2 > a.btn:not(.btn-sm)", count: 2
    assert_select ".card-header [aria-controls='user-skill-results'][aria-expanded=false]", count: 1
    assert_select "#user-skill-results.collapse:not(.show)" do
      assert_select "[role=group][aria-label='技能'] li [data-list-text]", count: 4
      assert_select ".badge", text: "待审核", count: 1
      assert_select "[role=group][aria-label='资质']", count: 0
    end
    assert_select "#benefits .row-cols-2 .col .btn", minimum: 1
  end

  test "short mixed skill results keep each status and renewal with the correct name" do
    skill = Skill.create!(name: "门诊 · 陪同", kind: 1, enabled: true)
    cert = Skill.create!(name: "培训合格证", kind: 2, enabled: true)
    @row.taker_skills.create!(skill: cert, status: 1, details: { reviewed: true, renewal: { status: "pending", reason: "内部复核说明" } })
    @row.taker_skills.create!(skill: skill, status: 1, details: { reviewed: true })
    @row.taker_skills.create!(skill: Skill.create!(name: "取药", kind: 1, enabled: true), status: 2)

    get admins_user_path(@user)
    assert_response :ok
    assert_select "[aria-controls='user-skill-results']", count: 0
    assert_select "[role=group][aria-label='技能']" do
      assert_select "li:first-child [data-list-text]", text: "门诊 · 陪同"
      assert_select "li:first-child .badge.bg-success-lt", text: "审核通过"
      assert_select "li:last-child .badge.bg-danger-lt", text: "已驳回"
    end
    assert_select "[role=group][aria-label='资质'] li", count: 1 do
      assert_select "[data-list-text]", text: "培训合格证"
      assert_select ".badge.bg-success-lt", text: "审核通过"
      assert_select ".badge.bg-warning-lt", text: "续证待审核"
    end
    refute_includes response.body, "内部复核说明"
  end

  test "only the live linked account reveals a result to support, with no profile endpoint or sensitive fields" do
    get admins_user_path(@user, q: "清风", page: 2)
    assert_select "a[href=?]", admins_taker_path(@row, from_user: @user.id, back: { q: "清风", page: 2 }), text: "查看档案"
    get admins_taker_path(@row, from_user: @user.id, back: { q: "清风", page: 2, other: "ignored" })
    assert_select "a[href=?]", admins_user_path(@user, q: "清风", page: 2), text: "返回用户详情"
    refute_includes response.body, "审核意见原文"
    support = create_authorized_admin!(username: "support", role: "customer_service")
    sign_in support
    get admins_user_path(@user)
    assert_response :success
    assert_includes response.body, "入驻审核 · 审核通过"
    assert_select ".card-header a.btn", text: "查可约时段"
    assert_select "#user-skill-results", count: 0
    [ @row.name, @row.phone, @row.nickname, @row.note, "审核意见原文", "/admins/takers", "人员管理" ].each { |value| refute_includes response.body, value }
    get admins_area_path(@city)
    refute_includes response.body, "主地区为此处"
    [ admins_takers_path, admins_taker_path(@row), new_admins_taker_path, edit_admins_taker_path(@row),
      admins_taker_path(@row, format: :json), admins_area_options_path(below: @city.id) ].each do |url|
      get url
      assert_response :forbidden
      refute_includes response.body, @row.name
    end
    assert_no_difference([ "Taker.count", "Log.count" ]) do
      post admins_takers_path, params: { taker: @attrs }
      assert_response :forbidden
      patch admins_taker_path(@row), params: { taker: @attrs }
      assert_response :forbidden
    end
    @row.update!(deleted_at: Time.current)
    get admins_user_path(@user)
    refute_includes response.body, "入驻审核"
    sign_in @admin
    get admins_taker_path(@row)
    assert_response :not_found
  end

  test "log visibility, replay across actors, revocation and direct reads" do
    get edit_admins_taker_path(@row)
    data = @attrs.merge(token: token)
    patch admins_taker_path(@row), params: { taker: data }
    log = Log.where(action: "taker.update").sole
    get admins_operation_log_path(log, operation: log.action, page: 2)
    assert_select "a[href=?]", admins_taker_path(@row, from_log: log.id, back: { operation: log.action, page: 2 })
    assert_includes response.body, "变更字段"
    refute_includes response.body, @row.phone
    refute_includes response.body, @attrs[:note]
    get edit_admins_taker_path(@row)
    data[:token] = token
    other = create_authorized_admin!(username: "another", role: "operator")
    sign_in other
    get admins_takers_path
    assert_response :success
    assert_includes response.body, other.username
    get admins_operation_log_path(log)
    assert_response :not_found
    patch admins_taker_path(@row), params: { taker: data }
    assert_response :conflict
    sign_in create_authorized_admin!(username: "global")
    get admins_operation_log_path(log)
    assert_response :success
    get edit_admins_taker_path(@row)
    assert_response :success
    sign_in @admin
    grant = Setting.find_by!(key: "admin_user_access:#{@admin.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @user.id ]))
    assert_no_difference("Log.count") { patch admins_taker_path(@row), params: { taker: data.merge(name: "撤权修改") } }
    assert_response :forbidden
    get admins_operation_log_path(log)
    assert_response :not_found
    get admins_user_path(@user)
    refute_includes response.body, "查看档案"
    get admins_taker_path(@row)
    assert_response :forbidden
    grant.destroy!
    assert_raises(TakerChange::Denied) { TakerChange.new(@admin, @row).save!(data) }
    assert_equal "陈佳", @row.reload.name
  end

  test "invalid fields retain input and token, log failure rolls back the entire edit and permits retry" do
    get edit_admins_taker_path(@row)
    data = @attrs.merge(token: token)
    patch admins_taker_path(@row), params: { taker: data.merge(name: "名" * 101, phone: " ", years: "3.5") }
    assert_response :unprocessable_content
    assert_select "#taker_token[value=?]", data[:token]
    assert_select "#taker_note", text: data[:note]
    assert_select ".invalid-feedback", minimum: 3
    before = @row.reload.attributes
    failure = ->(log) { raise ActiveRecord::RecordNotSaved if log.category == "personnel" }
    Log.set_callback(:create, :before, failure)
    begin
      assert_no_difference("Log.count") { patch admins_taker_path(@row), params: { taker: data } }
      assert_response :unprocessable_content
      assert_equal before, @row.reload.attributes
      assert_select "#taker_token[value=?]", data[:token]
      assert_select "#taker_name[value=?]", data[:name]
    ensure
      Log.skip_callback(:create, :before, failure)
    end
    assert_difference("Log.count") { patch admins_taker_path(@row), params: { taker: data } }
    assert_response :see_other
    assert_equal @attrs[:name], @row.reload.name
  end

  test "archived references are retained and cannot be restored over another live profile" do
    assert @user.business_history?
    @row.update!(deleted_at: Time.current)
    assert @user.business_history?
    refute @user.destroy
    assert_empty Taker.covering(@district)
    second = @row.dup
    second.update!(deleted_at: nil)
    assert_raises(ActiveRecord::RecordNotUnique) do
      Taker.transaction(requires_new: true) { @row.update!(deleted_at: nil) }
    end
    assert_equal second, Taker.live.find_by!(user: @user)
    assert_predicate @row.reload.deleted_at, :present?
  end

  test "area entry and personnel list retain filters, page and origin through detail and edit" do
    21.times { @row.dup.update!(user_id: nil) }
    context = { from_area: @district.id, back: { status: "disabled", q: "丰泽", page: 3 }, area_id: @district.id, q: "林", page: 2 }
    get admins_takers_path(context)
    assert_select "tbody tr", count: 2
    assert_select "a[href=?]", admins_area_path(@district, context[:back]), text: "返回地区详情"
    assert_select "a[href=?]", admins_taker_path(@row, context), text: "详情"
    get admins_taker_path(@row, context)
    assert_select "a[href=?]", admins_takers_path(context), text: "返回列表"
    get edit_admins_taker_path(@row, context.merge(via: "detail"))
    assert_select "a[href=?]", admins_taker_path(@row, context), text: "返回详情"
  end

  test "a partial edit preserves omitted public fields, and an unchanged form produces no history" do
    @row.update!(gender: 2, profile: @row.profile.merge("years" => 8, "intro" => "门诊报到", "tags" => %w[耐心 细致]))
    original = @row.attributes
    get edit_admins_taker_path(@row)
    partial = @attrs.slice(:area_id, :range_parent, :area_ids).merge(name: @row.name, token: token)
    assert_no_difference("Log.count") { patch admins_taker_path(@row), params: { taker: partial } }
    assert_response :see_other
    assert_equal original, @row.reload.attributes
    patch admins_taker_path(@row), params: { taker: partial.merge(note: "补充联系安排") }
    assert_response :see_other
    assert_equal original.except("note", "updated_at"), @row.reload.attributes.except("note", "updated_at")
    assert_equal [ "note" ], Log.where(action: "taker.update").sole.details["fields"]
  end

  test "a create failing at audit time leaves no record and the original form can be resubmitted" do
    get new_admins_taker_path
    data = @attrs.merge(token: token)
    fail_log = ->(log) { raise ActiveRecord::RecordNotSaved if log.action == "taker.create" }
    Log.set_callback(:create, :before, fail_log)
    begin
      assert_no_difference([ "Log.count", "Taker.count" ]) { post admins_takers_path, params: { taker: data } }
      assert_response :unprocessable_content
      assert_select "form[action=?]", admins_takers_path
      assert_select "#taker_token[value=?]", data[:token]
    ensure
      Log.skip_callback(:create, :before, fail_log)
    end
    assert_difference([ "Log.count", "Taker.count" ]) { post admins_takers_path, params: { taker: data } }
    assert_response :see_other
  end

  test "two app identities see one linked result, and an out of scope account has none" do
    apps = %w[care east].map do |appid|
      App.create!(provider: "wechat", status: "active", appid: appid, appsecret: SecureRandom.hex)
    end
    apps.each do |app|
      UserApp.create!(user: @user, app: app, openid: SecureRandom.hex)
      get admins_user_path(@user, app_id: app.id)
      assert_select "a[href=?]", admins_taker_path(@row, from_user: @user.id, back: { app_id: app.id })
    end
    support = create_authorized_admin!(username: "limited", role: "customer_service")
    grant = Setting.find_by!(key: "admin_user_access:#{support.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ apps.first.id ]))
    sign_in support
    get admins_user_path(@user, app_id: apps.first.id)
    assert_includes response.body, "审核通过"
    get admins_user_path(@user, app_id: apps.last.id)
    assert_response :not_found
    refute_includes response.body, "审核通过"
    grant.update!(settings: grant.settings.merge("app_ids" => []))
    get admins_user_path(@user)
    assert_response :not_found
    refute_includes response.body, "审核通过"
  end

  private

  def area(name, code, parent = nil, enabled = false)
    Area.create!(name: name, fullname: name, src: "fj", src_id: code, parent: parent, enabled: enabled)
  end

  def token
    css_select("#taker_token").first["value"]
  end
end
