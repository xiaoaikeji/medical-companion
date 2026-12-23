require "test_helper"

class TakerSchedulingTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @operator = create_authorized_admin!(username: "schedule_mgr", role: "operator")
    @support = create_authorized_admin!(username: "schedule_desk", role: "customer_service")
    @area = Area.create!(name: "江北", fullname: "江北区", src: "nj", src_id: 2, enabled: true)
    @user = User.create!(platform: "wechat", nickname: "松声")
    @taker = Taker.create!(area: @area, user: @user, name: "韩雯", nickname: "小韩", phone: "13800001122",
      status: 1, note: "内部记录", profile: { preferences: { excluded_service_ids: [] } })
    @service = Service.create!(name: "陪同检查", price: 9000, duration: 60, category: Category.create!(name: "陪诊", kind: "service"),
      location_type: "home", rules: { "requires_presence" => true, "no_skill_required" => true, "manual_approval_required" => true }, enabled: true)
    @settings = Setting.create!(key: "booking", settings: { max_days: 7 })
    @day = Date.tomorrow
    @weekly = @day.cwday.to_s
    @slot = { "start" => "09:00", "end" => "12:00", "scope" => "only", "service_ids" => [ @service.id.to_s ] }
    sign_in @operator
  end

  test "per-project changes preserve preferences and reject wrong actions, stale forms and revoked access" do
    @taker.update!(profile: { preferences: { excluded_service_ids: [ @service.id ] } })
    grant = project("grant")
    assert_select "[data-match=limited] .badge", text: "本人关闭"
    submit_project(grant.merge(operation: "block"))
    assert_not @taker.reload.blocked?(@service.id)
    submit_project(grant.merge(reason: " "))
    assert_response :unprocessable_content
    assert_select "[data-reopen]"
    assert_difference("Log.count") { submit_project(grant) }
    assert @taker.reload.approved?(@service.id)
    assert_no_difference("Log.count") { submit_project(grant) }
    submit_project(project("block"))
    assert @taker.reload.blocked?(@service.id)
    get admins_operation_log_path(Log.where(action: "taker.block").sole)
    assert_response :ok
    assert_includes response.body, "已限制"
    unblock = project("unblock")
    assert_select "[data-match=limited] .badge", text: "平台限制"
    assert_select "[data-match=limited]", text: /本人已关闭/
    submit_project(unblock)
    assert_not @taker.reload.blocked?(@service.id)
    assert @taker.excluded?(@service.id)
    revoke = project("revoke")
    @service.update!(name: "全程陪同")
    assert_no_difference("Log.count") { submit_project(revoke) }
    submit_project(project("revoke"))
    assert_not @taker.reload.approved?(@service.id)
    again = project("grant")
    sign_in @support
    submit_project(again)
    assert_response :forbidden
    sign_in @operator
    Setting.find_by!(key: "admin_user_access:#{@operator.id}").update!(settings: {})
    submit_project(again)
    assert_response :forbidden
    assert_not @taker.reload.approved?(@service.id)
  end

  test "weekly, adjacent periods, whole day rest and restoration preserve all unrelated data" do
    old = form(@weekly)
    assert_select "#schedule-editor button[aria-label='查看排班说明'][title*='不会取消已有预约']"
    assert_select "#schedule-editor", text: /保存前请核对已有预约/
    refute_includes response.body, "订单尚未接入"
    assert_difference("Log.count") { save(old, [ @slot, @slot.merge("start" => "12:00", "end" => "24:00", "scope" => "all") ]) }
    assert_response :see_other
    assert_equal [ @service.id ], on(@day).first["service_ids"]
    assert_not on(@day).last.key?("service_ids")
    assert_no_difference("Log.count") { save(old, [], "rest") }
    save(form(@day.iso8601), [], "rest")
    assert_empty on(@day)
    get schedule_admins_taker_path(@taker, month: @day.beginning_of_month.iso8601, q: "小韩", page: 2)
    assert_response :ok
    calendar = css_select("#taker-calendar").sole
    assert_equal({ "adjusted" => true, "periods" => [] }, JSON.parse(calendar["data-days"]).fetch(@day.iso8601))
    assert_includes calendar["data-url"], "page=2"
    assert_equal 2, on(@day + 7).size
    save(form(@day.iso8601), [ @slot.merge("start" => "14:00", "end" => "16:00") ])
    assert_equal "14:00", on(@day).sole["start"]
    save(form(@day.iso8601), [], "restore")
    assert_not @taker.reload.schedule["dates"].key?(@day.iso8601)
    assert_equal 2, on(@day).size
    assert_equal 1, @taker.status
    get admins_operation_log_path(Log.where(action: "taker.schedule").last)
    assert_includes response.body, "沿用每周排班"
    assert_includes response.body, "14:00"
  end

  test "invalid periods, disabled projects, role changes and log failures never partly save" do
    original = form(@weekly)
    [ [], [ @slot, @slot ], [ @slot.merge("start" => "24:00") ], [ @slot.merge("end" => "24:01") ],
      [ @slot.merge("service_ids" => []) ], [ @slot.merge("end" => "01:00") ] ].each do |rows|
      save(original, rows)
      assert_response :unprocessable_content
    end
    @service.update!(enabled: false)
    save(original, [ @slot ])
    assert_response :unprocessable_content
    @service.update!(enabled: true)
    grant = project("grant")
    callback = ->(log) { raise ActiveRecord::RecordNotSaved if log.category == "personnel" }
    begin
      Log.set_callback(:create, :before, callback)
      save(original, [ @slot ])
      assert_match(/未保存/, flash[:alert])
      submit_project(grant)
      assert_match(/未保存/, flash[:alert])
    ensure
      Log.skip_callback(:create, :before, callback)
    end
    assert_nil on(@day)
    assert_not @taker.approved?(@service.id)
    sign_in @support
    get schedule_admins_taker_path(@taker)
    assert_response :forbidden
    save(original, [ @slot ])
    assert_response :forbidden
    sign_in @operator
    Setting.find_by!(key: "admin_user_access:#{@operator.id}").update!(settings: {})
    save(original, [ @slot ])
    assert_response :forbidden
    assert_nil on(@day)
  end

  test "support sees only scoped results, source navigation works and the buyer is excluded" do
    grant = project("grant")
    assert_select "[data-match=limited] .badge", text: "待授权"
    submit_project(grant)
    get admins_taker_path(@taker)
    assert_select "[data-match=matched] .badge", text: "具备条件"
    save(form(@weekly), [ @slot ])
    args = { service_id: @service.id, place: @area.id, day: @day.iso8601, lookup: "1" }
    get admins_availability_path(args.merge(person: @taker.id, back: { q: "韩", page: "2" }))
    assert_response :ok
    assert_select "a[href=?]", admins_taker_path(@taker, q: "韩", page: "2")
    assert_select "#available-starts", text: /未选下单用户/
    assert_includes response.body, "09:00 – 11:00"
    sign_in @support
    get admins_availability_path(args.merge(person: @taker.id))
    assert_response :forbidden
    get admins_availability_path(args.merge(from_service: @service.id, person_id: @taker.id))
    assert_includes response.body, "09:00 – 11:00"
    get admins_availability_path(args.merge(from_user: @user.id, buyer_no: @user.user_no))
    assert_includes response.body, "下单用户与服务人员是同一人，无法接单。"
    get admins_availability_path(args.merge(from_user: @user.id))
    assert_includes response.body, "已授权"
    [ @taker.name, @taker.phone, @taker.note, "proofs", "操作原因", "/admins/takers" ].each { |secret| refute_includes response.body, secret }
    grant = Setting.find_by!(key: "admin_user_access:#{@support.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @user.id ]))
    get admins_availability_path(args.merge(from_user: @user.id))
    assert_response :ok
    get admins_area_options_path
    assert_response :forbidden
    get admins_area_options_path(from_user: @user.id)
    assert_equal [ @area.id.to_s ], response.parsed_body.pluck("value")
    grant.update!(settings: {})
    get admins_area_options_path(from_user: @user.id)
    assert_response :not_found
    get admins_availability_path(args.merge(from_user: @user.id))
    assert_response :not_found
  end

  test "buyer search and selection recheck the source, active status and current support scope" do
    other = User.create!(platform: "wechat", nickname: "松声客")
    disabled = User.create!(platform: "wechat", nickname: "松声旧号", status: "disabled")
    option = { "value" => @user.user_no, "text" => "松声 · #{@user.user_no}" }
    get admins_availability_buyers_path(person: @taker.id, q: @user.user_no)
    assert_equal [ option ], response.parsed_body
    sign_in @support
    get admins_availability_buyers_path(person: @taker.id)
    assert_response :forbidden
    get admins_availability_buyers_path(from_service: @service.id, q: "松声")
    assert_equal [ other.user_no, @user.user_no ], response.parsed_body.pluck("value")
    args = { from_user: @user.id, service_id: @service.id, place: @area.id, day: @day.iso8601, lookup: "1" }
    get admins_availability_path(args.merge(buyer_no: other.user_no))
    assert_select "select#buyer_no[data-user-options] option[selected]", text: "松声客 · #{other.user_no}"
    assert_select "button[aria-label='查看下单用户说明'][title*='自己下的订单']"
    grant = Setting.find_by!(key: "admin_user_access:#{@support.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @user.id, disabled.id ]))
    get admins_availability_buyers_path(from_user: @user.id, q: "松声")
    assert_equal [ option ], response.parsed_body
    [ other.user_no, disabled.user_no, "bad" ].each do |number|
      get admins_availability_path(args.merge(buyer_no: number))
      assert_select "#available-starts [role=alert]", text: /所选下单用户不可用/
      refute_includes response.body, "松声客"
      refute_includes response.body, "松声旧号"
    end
    grant.update!(settings: {})
    get admins_availability_buyers_path(from_user: @user.id)
    assert_response :not_found
    get admins_availability_buyers_path(from_service: @service.id)
    assert_response :forbidden
  end

  test "one weekly submission changes several days, groups equal shifts and resists repeat and stale writes" do
    ticket = form("3")
    shifts = { "3" => { mode: "work", slots: [ @slot ] }, "4" => { mode: "work", slots: [ @slot ] }, "6" => { mode: "rest" } }
    assert_difference("Log.count", 3) { batch(ticket, shifts) }
    assert_response :see_other
    week = @taker.reload.schedule["weekly"]
    assert_equal [ "3", "4", "6" ], week.keys.sort
    assert_equal week["3"], week["4"]
    assert_equal [], week["6"]
    assert_equal [ @service.id ], week["4"].sole["service_ids"]
    assert_no_difference("Log.count") { batch(ticket, shifts.merge("1" => { mode: "rest" })) }
    assert_nil @taker.reload.schedule.dig("weekly", "1")
    get admins_taker_path(@taker)
    assert_includes response.body, "周三至周四"
    assert_select "button[title=?]", @service.name
    assert_no_difference("Log.count") { batch(form("4"), shifts) }
    assert_match(/没有变化/, flash[:notice])
  end

  test "date batch restores an exception and adjusts another day without changing the weekly template" do
    first, second, third = (0..2).map { |i| (@day + i).iso8601 }
    save(form(@weekly), [ @slot ])
    assert_difference("Log.count", 3) do
      batch(form(first), [ first, second, third ].index_with { { mode: "rest" } })
    end
    assert_difference("Log.count", 2) do
      batch(form(first), { first => { mode: "restore" }, third => { mode: "work", slots: [ @slot.merge("end" => "11:15") ] } })
    end
    assert_equal "12:00", on(@day).sole["end"]
    assert_equal [], on(@day + 1)
    assert_equal "11:15", on(@day + 2).sole["end"]
    assert_equal on(@day), on(@day + 7)
    assert_not @taker.schedule["dates"].key?(first)
  end

  test "batch rejects mixed modes, untrusted payloads, invalid second days, log errors and lost access atomically" do
    ticket = form("3")
    pair = { "3" => { mode: "rest" }, "4" => { mode: "work", slots: [ @slot ] } }
    assert_no_difference("Log.count") do
      [ [], {}, { "4" => { mode: "work", slots: [ 42 ] } }, { @day.iso8601 => { mode: "rest" } } ].each do |bad|
        batch(ticket, bad)
        assert_response :bad_request
      end
      batch(ticket, pair.merge("4" => { mode: "work", slots: [ @slot, @slot ] }))
      assert_response :unprocessable_content
      assert_includes response.body, "周四"
      assert_equal [ "3", "4" ], JSON.parse(css_select("form[data-schedule]").sole["data-schedule"])["changes"].keys
      callback = ->(log) { raise ActiveRecord::RecordNotSaved if log.details["day"] == "4" }
      begin
        Log.set_callback(:create, :before, callback)
        batch(ticket, pair)
        assert_match(/未保存/, flash[:alert])
      ensure
        Log.skip_callback(:create, :before, callback)
      end
      Setting.find_by!(key: "admin_user_access:#{@operator.id}").update!(settings: {})
      batch(ticket, pair)
      assert_response :forbidden
    end
    assert_empty @taker.reload.schedule
  end

  test "project results name missing skills and a positive availability result hides irrelevant blocks" do
    a, b = %w[导诊 日语].map { |name| Skill.create!(name: name, kind: 1, enabled: true) }
    ServiceSkill.replace!(@service, [ [ a.id ] ])
    @service.update!(rules: { requires_presence: true })
    get admins_taker_path(@taker)
    assert_select "[data-match=limited] .badge", text: "不满足"
    assert_includes response.body, "缺少导诊"
    assert_not_includes response.body, "第1组能力条件未满足"
    assert_select "button[data-bs-target^='#project-grant']", count: 0
    @taker.taker_skills.create!(skill: a, status: 1)
    save(form(@weekly), [ @slot ])
    args = { person: @taker.id, service_id: @service.id, place: @area.id, day: @day.iso8601, lookup: "1" }
    get admins_availability_path(args)
    assert_select "input[name='skills[]'][type=checkbox]"
    assert_includes response.body, "当天可约"
    refute_includes response.body, "排班无法连续覆盖"
    ServiceSkill.replace!(@service, [ [ a.id, b.id ] ])
    get admins_availability_path(args.merge(skills: [ b.id ]))
    assert_select "select[multiple][name='skills[]']"
    assert_includes response.body, "当天不可约"
    assert_includes response.body, "未满足指定能力（日语）"
    refute_includes response.body, "专项授权 ·"
  end

  private

  def batch(data, days)
    patch update_schedule_admins_taker_path(@taker), params: { shift: data.merge(changes: days.to_json) }
  end

  def project(action)
    get admins_taker_path(@taker)
    assert_response :ok
    token = css_select("#project-#{action}-#{@service.id} input[name='project_change[token]']").first
    { operation: action, service_id: @service.id, reason: "完成项目复核", token: token["value"] }
  end

  def submit_project(data)
    post change_project_admins_taker_path(@taker), params: { project_change: data }
  end

  def form(day)
    get schedule_admins_taker_path(@taker, day: day)
    assert_response :ok
    { token: css_select("#shift_token").first["value"], day: day }
  end

  def save(data, rows, mode = "work")
    slots = rows.each_with_index.to_h { |row, index| [ index.to_s, row ] }
    patch update_schedule_admins_taker_path(@taker), params: { shift: data.merge(mode: mode, slots: slots) }
  end

  def on(day)
    TakerSchedule.new(@taker.reload.schedule).on(day)
  end
end
