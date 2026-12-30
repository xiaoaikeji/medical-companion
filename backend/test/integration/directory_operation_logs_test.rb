require "test_helper"

class DirectoryOperationLogsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @a, @b = %w[a b].map { |key| App.create!(provider: "wechat", status: "active", appid: "directory_log_#{key}") }
    @writer, @manager = %w[writer manager].map { |key| create_authorized_admin!(username: key, role: "operator") }
    @root = create_authorized_admin!(username: "audit_owner")
    @area = Area.create!(src: "log", src_id: 10, name: "杭州市", fullname: "杭州市", enabled: true)
    @other = Area.create!(src: "log", src_id: 20, name: "南昌市", fullname: "南昌市", enabled: true)
    @campus = Hospital.create!(area: @area, name: "示例医院东院区", address: "示例路旧值")
    @booking = Setting.create!(key: "booking")
    change("area", @area).area(@area.id, { note: "内部留档测试值-061" })
    change("hospital", @campus).hospital(@campus.id,
      { area_id: @area.id, name: @campus.name, address: "示例路内部新值", enabled: true })
    change("default_area_id", @booking).setting("default_area_id", @area.id.to_s)
    change("hospital_enabled", @booking).setting("hospital_enabled", "1")
    @targets = { "area" => @area, "hospital" => @campus, "default_area_id" => @booking, "hospital_enabled" => @booking }
    @directory = @targets.to_h { |kind, target| [ kind, Directory::Change.history(kind, target).sole ] }
    @personal = [ @writer, @manager, @root ].index_with { |actor| own_log(actor) }
  end

  test "Q01 and Q10 the global administrator sees all four actions and safe readable details" do
    sign_in @root
    labels = %w[修改地区 修改院区 修改默认地区 修改医院列表开关]
    names = [ @area.full_path, "#{@campus.name} ##{@campus.id}", "默认地区", "医院列表" ]
    @directory.values.zip(labels, names).each do |log, action, target|
      get admins_operation_logs_path(operation: log.action)
      assert_response :ok
      assert_select "tbody tr", count: 1, text: /#{Regexp.escape(action)}.*writer.*#{Regexp.escape(target)}.*成功/m
      assert_select "tbody a[href=?]", admins_operation_log_path(log, operation: log.action)
      get admins_operation_log_path(log, operation: log.action)
      assert_response :ok
      { "操作类型" => action, "对象" => target, "操作人" => "writer", "结果" => "成功",
        "配置版本" => "1", "操作时间" => /\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}/ }.each do |field, value|
        assert_select "dt", text: field
        assert_select "dd", text: value
      end
      refute_includes response.body, "内部留档测试值-061"
      refute_includes response.body, "示例路内部新值"
      assert_select "th", text: /修改前|修改后/, count: 0
    end
    assert_equal "内部留档测试值-061", @directory.fetch("area").reload.details.dig("after", "note")
    assert_equal [ "示例路旧值", "示例路内部新值" ],
      @directory.fetch("hospital").reload.details.values_at("before", "after").map { |s| s["address"] }
  end

  test "only private directory history keeps the saved notes while requests and ordinary logs redact them" do
    sign_in @manager
    @area.reload
    patch admins_area_path(@area), params: { revision: Directory::Change.revision("area", @area, Directory.booking),
      area: { note: " 地区留档新值 " } }
    assert_response :see_other
    refute_includes request.filtered_parameters.to_s, "地区留档新值"
    area_log = Directory::Change.history("area", @area).order(:id).last
    assert_equal [ "内部留档测试值-061", "地区留档新值" ], area_log.details.values_at("before", "after").map { |row| row["note"] }

    @campus.reload
    change("hospital", @campus).hospital(@campus.id, { area_id: @area.id, note: " 院区留档新值 " })
    hospital_log = Directory::Change.history("hospital", @campus).order(:id).last
    assert_nil hospital_log.details.dig("before", "note")
    assert_equal "院区留档新值", hospital_log.details.dig("after", "note")
    [ area_log, hospital_log ].each do |log|
      get admins_operation_log_path(log)
      assert_response :ok
      refute_includes response.body, "留档新值"
      refute_includes response.body, "内部留档测试值-061"
    end

    ordinary = Log.record!(category: "settings", action: "other", actor: @manager, target: @area,
      details: { after: { note: "不可写入" } })
    assert_equal "[FILTERED]", ordinary.reload.details.dig("after", "note")
  end

  test "same names, renames, archive and missing snapshots keep event identity" do
    sign_in @manager
    attrs = { area_id: @other.id, address: "绝不回显", name: @campus.name, enabled: true }
    campus = Directory::Change.new(actor: @writer, revision: nil).hospital(nil, attrs)
    names = [ campus.name, "第一次改名", "第二次改名" ]
    names.drop(1).each do |name|
      change("hospital", campus.reload).hospital(campus.id, attrs.merge(name: name))
    end
    change("hospital", campus.reload).hospital(campus.id, {}, action: "archive", reason: "关闭")
    history = Directory::Change.history("hospital", campus).order(:id)
    assert_equal 4, history.count
    get admins_operation_logs_path(operation: "directory.hospital")
    assert_select "tbody tr", count: 5
    assert_includes response.body, "#{@campus.name} ##{@campus.id}"
    history.zip(names + [ names.last ]).each_with_index do |(log, name), index|
      get admins_operation_log_path(log)
      assert_response :ok
      assert_select "dd", text: "#{name} ##{campus.id}"
      assert_select "dd", text: index.zero? ? "新增院区" : "修改院区"
      refute_includes response.body, "绝不回显"
    end
    legacy = Log.record!(category: "settings", action: "directory.hospital", actor: @writer, target: campus)
    get admins_operation_log_path(legacy)
    assert_select "dd", text: "院区 ##{campus.id}"
    refute_includes response.body, names.last
  end

  test "Q02 and Q03 a maintainer sees own regular logs and the four colleague changes only" do
    sign_in @manager
    not_directory = Setting.create!(key: "audit_test_other")
    disallowed = [
      @personal.fetch(@root), @personal.fetch(@writer),
      Log.record!(category: "settings", action: "directory.hospital_enabled", actor: @writer, target: not_directory),
      Log.record!(source: "job", category: "settings", action: "directory.area", actor: @writer, target: @area),
      Log.record!(category: "settings", action: "directory.area", actor: @writer, target: @campus)
    ]
    assert_no_difference "Log.count" do
      list(@personal.fetch(@manager), *@directory.values, hidden: disallowed)
      @directory.each_value do |log|
        get admins_operation_log_path(log)
        assert_response :ok
        assert_select "dt", text: /^(IP|请求编号)$/, count: 0
        assert_select "a", text: "查看业务记录", count: 0
      end
      disallowed.each do |log|
        get admins_operation_log_path(log)
        assert_response :not_found
      end
      get admins_operation_logs_path(operation: @personal.fetch(@writer).action, actor_id: @writer.id)
      assert_select "tbody tr", count: 1
      assert_select "tbody td", text: "##{@personal.fetch(@manager).id}"
    end
  end

  test "Q04 only A operator reads the shared list, not configuration log or old link" do
    observer = scoped_actor("only_a", "operator", [ @a.id ])
    sign_in observer
    assert_read_only_directory
    assert_no_directory_history(observer)
  end

  test "Q05 enumerated A and B customer service can view own normal log only" do
    observer = scoped_actor("named_desk", "customer_service", [ @a.id, @b.id ])
    sign_in observer
    assert_read_only_directory
    assert_no_directory_history(observer)
  end

  test "Q06 scoped superadmin still has own normal logs without directory history" do
    observer = scoped_actor("restricted_owner", "super_admin", [ @a.id ])
    sign_in observer
    get admins_areas_path
    assert_response :forbidden
    assert_no_directory_history(observer)
    get admins_operation_logs_path
    assert_select "select[name=actor_id]", count: 0
  end

  test "Q07 old list and detail links recheck permissions after grant reduction and disable" do
    sign_in @manager
    filters = { operation: "directory.area", directory_target: @area.id }
    list_path = admins_operation_logs_path(filters)
    log = @directory.fetch("area")
    detail_path = admins_operation_log_path(log, filters)
    get list_path
    assert_response :ok
    assert_match "no-store", response.headers.fetch("Cache-Control")
    assert_select "a[href=?]", detail_path
    get detail_path
    assert_response :ok
    assert_match "no-store", response.headers.fetch("Cache-Control")
    grant = Setting.find_by!(key: "admin_user_access:#{@manager.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @a.id ]))
    [ list_path, detail_path, admins_operation_log_path(log) ].each do |path|
      get path
      assert_response :not_found
      refute_includes response.body, "内部留档测试值-061"
      refute_includes response.body, "配置版本"
    end
    assert_no_directory_history(@manager, personal: @personal.fetch(@manager))
    @manager.update!(enabled: false)
    [ list_path, detail_path, admins_operation_logs_path ].each do |path|
      get path
      assert_redirected_to new_admin_session_path
    end
  end

  test "Q08 a real update records one version, no-op and failed save do not add another" do
    sign_in @manager
    logs = -> { Directory::Change.history("area", @area).count }
    assert_difference logs, 1 do
      save_area(15)
      assert_response :see_other
    end
    row = Directory::Change.history("area", @area).order(:id).last
    assert_equal [ 0, 15 ], row.details.values_at("before", "after").map { |snapshot| snapshot["sort"] }
    assert_equal 2, row.details["version"]
    assert_no_difference logs do
      save_area(15)
      assert_response :see_other
      save_area(-1)
      assert_response :unprocessable_content
    end
    assert_equal 15, @area.reload.sort
    get admins_operation_logs_path(operation: row.action, directory_target: @area.id)
    assert_select "tbody td", text: "##{row.id}", count: 1
  end

  test "Q09 legacy links preserve target and actor scope, and no duplicate history buttons remain" do
    change("area", @other).area(@other.id, { sort: 9 })
    other_log = Directory::Change.history("area", @other).sole
    sign_in @manager
    [ admins_areas_path, admins_hospitals_path, edit_admins_area_path(@area), edit_admins_hospital_path(@campus),
      admins_booking_settings_path ].each do |path|
      get path
      assert_response :ok
      assert_select "a[href*='/history']", count: 0
      refute_includes response.body, "查看历史"
    end

    @targets.each do |kind, target|
      legacy = admins_directory_history_path(kind, **({ target: target.id } unless target.is_a?(Setting)).to_h)
      filters = { operation: "directory.#{kind}", directory_target: target.id }
      get legacy
      assert_redirected_to admins_operation_logs_path(filters)
      follow_redirect!
      log = @directory.fetch(kind)
      assert_response :ok
      assert_select "tbody tr", count: 1
      assert_select "form[role=search] input[name=directory_target][value=?]", target.id.to_s
      assert_select "form[role=search] .btn-list + .col-auto .badge", text: /对象 ##{target.id}/
      assert_select "tbody a[href=?]", admins_operation_log_path(log, filters)
      get admins_operation_log_path(log, filters)
      assert_select "a[href=?]", admins_operation_logs_path(filters), text: "返回列表"
    end

    get admins_operation_log_path(other_log, operation: other_log.action, directory_target: @area.id)
    assert_response :not_found
    get admins_operation_logs_path(operation: "directory.area", directory_target: @area.id, actor_id: @manager.id)
    assert_select "tbody tr", count: 0
    get admins_operation_logs_path(operation: "directory.area", directory_target: "bad-target")
    assert_response :not_found
    get admins_directory_history_path("area", target: "bad-target")
    assert_response :not_found
    get admins_directory_history_path("default_area_id", target: "bad-target")
    assert_response :not_found
    get admins_operation_logs_path(operation: "admin.password", directory_target: @area.id)
    assert_response :not_found
    get admins_operation_logs_path(operation: "directory.area", directory_target: @other.id)
    assert_select "tbody td", text: "##{other_log.id}"
    assert_select "tbody td", text: "##{@directory.fetch('area').id}", count: 0
  end

  private

  def change(kind, row, actor = @writer)
    Directory::Change.new(actor: actor, revision: Directory::Change.revision(kind, row, Directory.booking))
  end

  def own_log(actor)
    Log.record!(category: "security", action: "admin.password", actor: actor, target: actor)
  end

  def scoped_actor(name, role, apps)
    Admin.create!(username: name, role: role).tap do |actor|
      Setting.create!(key: "admin_user_access:#{actor.id}", settings: { role: role, app_ids: apps, user_ids: "all" })
    end
  end

  def list(*visible, hidden:)
    get admins_operation_logs_path
    assert_response :ok
    visible.each { |row| assert_select "tbody td", text: "##{row.id}" }
    hidden.each { |row| assert_select "tbody td", text: "##{row.id}", count: 0 }
  end

  def assert_read_only_directory
    [ admins_areas_path, admins_area_path(@area), admins_hospitals_path, admins_hospital_path(@campus), admins_booking_settings_path ].each do |path|
      get path
      assert_response :ok
      assert_select "a[href*='/history'], #entry-form, #booking-settings-form", count: 0
    end
  end

  def assert_no_directory_history(actor, personal: own_log(actor))
    prior = Log.record!(category: "settings", action: "directory.area", actor: actor, target: @area)
    list(personal, hidden: @directory.values + [ @personal.fetch(@writer), prior ])
    get admins_operation_log_path(personal)
    assert_response :ok
    [ *@directory.values, prior ].each do |log|
      get admins_operation_logs_path(operation: log.action)
      assert_select "tbody tr", count: 0
      get admins_operation_log_path(log)
      assert_response :not_found
    end
    get admins_operation_logs_path(operation: "directory.area", directory_target: @area.id)
    assert_response :not_found
    @targets.each do |kind, target|
      get admins_directory_history_path(kind, **({ target: target.id } unless target.is_a?(Setting)).to_h)
      assert_response :forbidden
    end
  end

  def save_area(sort)
    patch admins_area_path(@area), params: { revision: Directory::Change.revision("area", @area.reload, Directory.booking), area: { sort: sort } }
  end
end
