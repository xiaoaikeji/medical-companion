require "test_helper"

class ServiceDirectoryTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @manager = create_authorized_admin!(username: "stage_manager", role: "operator")
    @admin = create_authorized_admin!(username: "stage_owner")
    @clerk = create_authorized_admin!(username: "stage_help", role: "customer_service")
    sign_in @manager
    @city = node(10, "杭州市")
    @west = node(11, "西湖区", @city)
    @east = node(12, "上城区", @city)
    @other = node(20, "南昌市")
    @campus = Hospital.create!(area: @west, name: "示例医院", address: "西路 1 号", enabled: true)
    @checks = Hospital.business_reference_checks
  end

  teardown { Hospital.business_reference_checks = @checks }

  test "W01 shared configuration is never writable by a scoped owner or clerk or by a revoked grant" do
    sign_in @clerk
    [ admins_areas_path, admins_hospitals_path, admins_hospital_path(@campus), admins_area_path(@west) ].each do |path|
      get path
      assert_response :ok
      refute_includes response.body, "查看历史"
      assert_select "#entry-form, #directory-setting", count: 0
    end
    not_allowed
    [ create_authorized_admin!(username: "limited"), Admin.create!(username: "missing", role: "operator") ].each do |actor|
      Setting.find_by(key: "admin_user_access:#{actor.id}")&.update!(settings: { role: actor.role, app_ids: "all", user_ids: [ 1 ] })
      sign_in actor
      get admins_areas_path
      assert_response :forbidden
      get admins_area_options_path
      assert_response :forbidden
      not_allowed
    end
    sign_in @manager
    get edit_admins_area_path(@city)
    assert_response :ok
    Setting.find_by!(key: "admin_user_access:#{@manager.id}").destroy!
    not_allowed
    @manager.update!(enabled: false)
    get admins_hospitals_path
    assert_redirected_to new_admin_session_path
  end

  test "W02 default clearing shares the close transaction and opening does not create a default" do
    refute @west.enabled?
    assert_raises(Directory::Change::Conflict) { setting("default_area_id", @city.id.to_s) }
    open(@west)
    assert_equal @west, @west.covered_by
    assert_nil @east.covered_by
    assert_nil @city.covered_by
    open(@city)
    open(@west, false)
    assert_equal @city, @west.reload.covered_by
    open(@west)
    setting("default_area_id", @city.id.to_s)
    setting("default_area_id", "")
    assert_nil Directory.booking.settings.fetch("default_area_id")
    setting("default_area_id", @city.id.to_s)
    open(@city, false)
    assert_nil Directory.booking.settings.fetch("default_area_id")
    assert_equal @west, @west.reload.covered_by
    assert_nil @east.reload.covered_by
    assert_equal 4, Directory::Change.history("default_area_id", Directory.booking).size
    open(@city)
    assert_nil Directory.booking.settings.fetch("default_area_id")
  end

  test "W03 search, filter by branch, conflicts and region change confirmation" do
    get admins_areas_path(location_id: @city.id, q: "西")
    assert_select "tbody tr", count: 1
    get admins_hospitals_path(location_id: @other.id)
    assert_includes response.body, "没有符合条件"
    data = { area_id: @east.id, name: @campus.name, address: @campus.address }
    post admins_hospitals_path, params: { hospital: data }
    assert_response :see_other
    post admins_hospitals_path, params: { hospital: data }
    assert_response :unprocessable_content
    assert_select "#name-error"
    data[:address] = "新路 2 号"
    patch admins_hospital_path(@campus), params: { revision: version("hospital", @campus), hospital: data }
    assert_response :unprocessable_content
    assert_equal @west, @campus.reload.area
    patch admins_hospital_path(@campus), params: { revision: version("hospital", @campus), hospital: data.merge(location_confirmed: "1") }
    assert_response :see_other
    assert_equal @east, @campus.reload.area
  end

  test "W04 coordinate pair required and numeric bounds tested against raw input" do
    [ [ 120, "" ], [ "", 30 ], [ 181, 30 ], [ 122, -91 ], [ "abc", 30 ], [ "120x", "30" ], [ "0", "0" ] ].each do |lng, lat|
      @campus.assign_attributes(longitude: lng, latitude: lat)
      refute @campus.valid?, [ lng, lat ].inspect
    end
    @campus.update!(longitude: "120.1133119", latitude: "30.1244792")
    assert_equal [ "120.1133119", "30.1244792" ], [ @campus.reload.longitude, @campus.latitude ].map { |n| n.to_s("F") }
    assert_not @campus.destroy
  end

  test "W05 archive blocks on real test references or lookup failure; reason and restore conflicts" do
    klass = Class.new(ApplicationRecord) { self.table_name = "temporary_campus_links" }
    klass.connection.create_table(klass.table_name) { |t| t.references :hospital, foreign_key: { on_delete: :restrict } }
    link = klass.create!(hospital_id: @campus.id)
    status = :normal
    Hospital.protect_business_reference("仍有进行中关联") do |row|
      raise "unavailable private detail" if status == :error
      klass.exists?(hospital_id: row.id)
    end
    [ :normal, :error ].each do |value|
      status = value
      transition("archive", "测试依赖")
      refute @campus.reload.archived?
      refute_includes flash[:alert], "private detail"
    end
    status = :normal
    link.destroy!
    transition("archive", " ")
    refute @campus.reload.archived?
    assert_empty Directory::Change.history("hospital", @campus)
    transition("archive", "场地维护")
    assert @campus.reload.archived?
    assert_not @campus.enabled?
    other = Hospital.create!(area: @west, name: @campus.name, address: @campus.address)
    transition("restore", "恢复")
    assert @campus.reload.archived?
    other.update!(address: "其他地址")
    transition("restore", " ")
    assert @campus.reload.archived?
    transition("restore", "恢复营业")
    assert_not @campus.reload.archived?
    refute @campus.enabled?
    assert_equal %w[场地维护 恢复营业], Directory::Change.history("hospital", @campus).order(:id).map { |row| row.details["reason"] }
  end

  test "W06 guarded history bookmarks lead to the unified log without showing other operations" do
    open(@city)
    record = Directory::Change.history("area", @city).sole
    assert_equal [ false, true ], %w[before after].map { |key| record.details.dig(key, "enabled") }
    assert_equal 1, record.details["version"]
    assert record.details["effective_at"].present?
    sign_in @admin
    patch admins_area_path(@city), params: { revision: version("area", @city), area: { note: "第二次修改" } }
    assert_response :see_other
    sign_in @manager
    filters = { operation: "directory.area", directory_target: @city.id }
    get admins_directory_history_path("area", target: @city.id)
    assert_redirected_to admins_operation_logs_path(filters)
    follow_redirect!
    assert_response :ok
    assert_select "tbody tr", count: 2
    latest = Directory::Change.history("area", @city).order(:id).last
    assert_select "tbody a[href=?]", admins_operation_log_path(latest, filters)
    get admins_operation_log_path(latest, filters)
    assert_response :ok
    assert_select "dt", text: "配置版本"
    assert_select "dd", text: "2"
    assert_select "dd", text: "内部备注"
    refute_includes response.body, "第二次修改"
    assert_equal "第二次修改", latest.reload.details.dig("after", "note")
    get admins_directory_history_path("area", target: @city.id, actor_id: @manager.id, date_range: Date.current.iso8601)
    follow_redirect!
    assert_response :ok
    assert_select "tbody tr", count: 1
    assert_select "tbody td", text: "##{record.id}"
    get admins_directory_history_path("area", target: @city.id, date_range: "2026-02-31")
    follow_redirect!
    assert_response :unprocessable_content
    assert_select "form[data-date-search] .list-feedback #log-date-range-error", count: 1
    get admins_directory_history_path("wechat", target: @city.id)
    assert_response :not_found
  end

  test "W07 history error rolls back application data; repeated saves, old edits and unrelated configuration" do
    Setting.create!(key: "booking", settings: { unrelated: "not-for-browser" })
    prior = version("area", @city)
    open(@city)
    assert_raises(Directory::Change::Conflict) { change(prior).area(@city.id, { enabled: false }) }
    assert_no_difference("Log.count") { open(@city) }
    setting("hospital_enabled", "1")
    setting("hospital_enabled", "0")
    assert_equal({ "hospital_enabled" => false, "unrelated" => "not-for-browser" }, Directory.booking.settings)
    refute_includes Directory::Change.history("hospital_enabled", Directory.booking).pluck(:details).to_json, "not-for-browser"
    get admins_directory_history_path("hospital_enabled")
    follow_redirect!
    assert_response :ok
    refute_includes response.body, "not-for-browser"
    Log.connection.add_check_constraint(:logs, "action <> 'directory.default_area_id'", name: "force_history_failure")
    assert_raises(ActiveRecord::StatementInvalid) { setting("default_area_id", @city.id.to_s) }
    refute Directory.booking.settings.key?("default_area_id")
    assert_empty Directory::Change.history("default_area_id", Directory.booking)
  end

  test "directory tables show complete IDs and timestamps and do not parse campus names" do
    setting("hospital_enabled", "1")
    beijing = Area.create!(id: 12345678, src: "test", src_id: 55, name: "北京", fullname: "北京市",
      updated_at: Time.zone.parse("2022-05-09 09:43"))
    name = "示例医院（大学附属医院）第一院区"
    Hospital.create!(id: 1234, area: beijing, name: name, address: "东路 2 号", enabled: true)
    get admins_areas_path(q: "北京")
    assert_select "tbody td:first-child.text-nowrap", text: "#12345678"
    assert_select ".directory-time.text-nowrap", text: "2022-05-09 09:43"
    get admins_hospitals_path(q: "第一院区")
    assert_select "tbody td:first-child.text-nowrap", text: "#1234"
    assert_select ".directory-name [data-list-text]", text: name
    assert_select ".directory-location", text: /北京市.*未覆盖/m
    assert_select ".directory-detail [data-list-text]", text: "东路 2 号"
    assert_select "tbody .directory-status", text: /已启用.*地区未开放/m
    assert_select ".directory-table .text-end", count: 0
  end

  test "list switches preserve the directory fields, version, context and default warning" do
    open(@city)
    setting("default_area_id", @city.id.to_s)
    context = { q: @city.name, status: "enabled" }
    get admins_areas_path(context)
    assert_select "#disable_area_#{@city.id}", text: /清空默认地区/
    assert_select "#status_area_#{@city.id} button", text: "关闭"
    revision = css_select("#status_area_#{@city.id} input[name=revision]").sole["value"]
    assert_equal version("area", @city), revision
    patch status_admins_area_path(@city, context), params: { enabled: "0", revision: revision, sort: 17 }
    assert_redirected_to admins_areas_path(context)
    assert_not @city.reload.enabled?
    assert_not_equal 17, @city.sort
    assert_nil Directory.booking.settings["default_area_id"]
    patch status_admins_area_path(@city), params: { enabled: "1", revision: revision }
    assert_not @city.reload.enabled?
    get admins_areas_path
    assert_select "#status_area_#{@city.id} button", text: "开放"
    patch status_admins_area_path(@city), params: { enabled: "1", revision: version("area", @city) }
    assert @city.reload.enabled?
    assert_nil Directory.booking.settings["default_area_id"]
  end

  test "campus status respects archive, authorization and existing data" do
    get admins_hospitals_path
    assert_select "#status_hospital_#{@campus.id} button", text: "停用"
    assert_select "#archive_hospital_#{@campus.id} textarea[name=directory_reason][required]"
    url = status_admins_hospital_path(@campus)
    prior = @campus.attributes.except("enabled", "updated_at")
    patch url, params: { enabled: "0", revision: version("hospital", @campus), name: "不应修改" }
    refute @campus.reload.enabled?
    assert_equal prior, @campus.attributes.except("enabled", "updated_at")
    get admins_hospitals_path
    assert_select "#status_hospital_#{@campus.id} button", text: "启用"
    patch url, params: { enabled: "1", revision: version("hospital", @campus) }
    assert @campus.reload.enabled?
    transition("archive", "测试归档")
    assert @campus.reload.archived?
    get admins_hospitals_path
    assert_select "#status_hospital_#{@campus.id}", count: 0
    assert_select "td button", text: "恢复"
    patch url, params: { enabled: "1", revision: version("hospital", @campus) }
    refute @campus.reload.enabled?
    sign_in @clerk
    get admins_hospitals_path
    assert_select "td form", count: 0
    [ url, status_admins_area_path(@city) ].each do |path|
      patch path, params: { enabled: "1" }
      assert_response :forbidden
    end
  end

  private

  def node(id, label, parent = nil)
    Area.create!(src: "test", src_id: id, name: label, fullname: label, parent: parent)
  end

  def version(kind, record) = Directory::Change.revision(kind, record, Directory.booking)
  def change(revision) = Directory::Change.new(actor: @manager, revision: revision)
  def setting(kind, val) = change(version(kind, Directory.booking)).setting(kind, val)

  def open(row, enabled = true)
    change(version("area", row.reload)).area(row.id, { enabled: enabled })
    row.reload
  end

  def transition(action, reason)
    patch public_send("#{action}_admins_hospital_path", @campus),
      params: { revision: version("hospital", @campus), directory_reason: reason }
    assert_response :see_other
  end

  def not_allowed
    [ edit_admins_area_path(@city), new_admins_hospital_path, admins_directory_history_path("area", target: @west.id) ].each do |path|
      get path
      assert_response :forbidden
    end
    assert_no_difference("Log.where(category: 'settings').count") do
      patch admins_area_path(@city), params: { revision: version("area", @city), area: { enabled: true } }
      assert_response :forbidden
      post admins_hospitals_path, params: { hospital: { name: "不能创建" } }
      assert_response :forbidden
      refute @city.reload.enabled?
    end
  end
end
