require "test_helper"

class DirectoryFormCorrectionsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @operator = create_authorized_admin!(username: "correction_operator", role: "operator")
    sign_in @operator
    @city = area(10, "杭州市")
    @other = area(11, "西湖区", parent: @city)
    @config = Setting.create!(key: "booking", settings: { default_area_id: @city.id, hospital_enabled: true })
    @hospital = Hospital.create!(area: @city, name: "复验医院", address: "演示地址", enabled: true, longitude: 120.12, latitude: 30.28)
  end

  test "campus dialogs reset only the transition reason on list and editor" do
    [ false, true ].each do |archived|
      @hospital.update!(deleted_at: Time.current, enabled: false) if archived
      get admins_hospitals_path
      assert_select "#archive_hospital_#{@hospital.id}[data-action-dialog] form textarea[name=directory_reason][required]", count: 1
      get edit_admins_hospital_path(@hospital)
      assert_select "#archive-campus[data-action-dialog] #transition-form textarea[name=directory_reason][required]", count: 1
      assert_select "[data-action-dialog] #entry-form", count: 0
      assert_select "#entry-form", count: archived ? 0 : 1
    end
  end

  test "campus information and opening settings stay separate when archived" do
    get admins_hospital_path(@hospital)
    assert_select "main .page-header a[href=?]", edit_admins_hospital_path(@hospital), text: "编辑"
    assert_select "main section.card.mb-3 .card-title", text: @hospital.name
    assert_select "main section.card.mb-3 + section.card .card-title", text: "开放设置"
    @hospital.update!(deleted_at: Time.current, enabled: false)
    get edit_admins_hospital_path(@hospital, status: "archived")
    assert_select "main .page-header a[href=?]", admins_hospitals_path(status: "archived"), text: "返回列表"
    assert_select "main section.card.mb-3 .badge", text: "已归档"
    assert_select "main section.card.mb-3 + section.card .card-title", text: "开放设置"
    assert_select "#entry-form", count: 0
  end

  test "new and edited campuses share fields and responsive columns" do
    layouts = [ new_admins_hospital_path, edit_admins_hospital_path(@hospital) ].map do |path|
      get path
      assert_response :ok
      assert_equal %w[院区信息 开放设置], css_select("#entry-form.gap-3 > section.card .card-title").map(&:text)
      assert_select "#entry-form > section.card:first-of-type #hospital_address"
      assert_select "#entry-form > section.card:last-of-type #hospital_enabled"
      assert_select "#entry-form button[data-admin-submit]", count: 1
      assert_select "#hospital_name[placeholder=?]", "填写医院名称和院区"
      assert_select "#hospital_address[placeholder=?]", "门牌与入口"
      css_select("#entry-form .row > div").map { |node| node["class"] }
    end
    assert_equal %w[col-md-6 col-md-6 col-12 col-md-6 col-md-6 col-12], layouts.first
    assert_equal layouts.first, layouts.last
  end

  test "L11 reopening an out-of-range region page goes to last valid filtered page not empty" do
    areas = (1..21).map { |i| area(100+i, "末页地区 #{i}", parent: @city) }
    context = { q: "末页地区", status: "enabled", location_id: @city.id, page: 2 }
    get admins_areas_path(context)
    assert_select "tbody tr", count: 1
    get edit_admins_area_path(areas.last, context)
    revision = revision_of
    patch admins_area_path(areas.last, context), params: { revision: revision, area: { enabled: "false" } }
    assert_redirected_to admins_areas_path(context)
    follow_redirect!
    assert_redirected_to admins_areas_path(context.except(:page))
    follow_redirect!
    assert_response :ok
    assert_select "tbody tr", count: 20
    assert_select "input[name=q][value='末页地区']"
    assert_select "#location_id option[value=?][selected]", @city.id.to_s
    assert_select "input[name=status][value=enabled]"
    refute areas.last.reload.enabled?
    get admins_areas_path(context.merge(q: "确实没有"))
    assert_response :redirect
    follow_redirect!
    assert_select "tbody tr", count: 0
    assert_match /没有符合条件的记录/, response.body
  end

  test "L08 no-result only at zero, final hospital page preserved on edit, clamped after disabling" do
    rows = (1..21).map { |i| campus("末页院区 #{i}") }
    context = { q: "末页院区", status: "enabled", location_id: @city.id, page: 2 }
    get edit_admins_hospital_path(rows.last, context)
    patch admins_hospital_path(rows.last, context), params: { revision: revision_of, hospital: attrs(rows.last, note: "保持页码") }
    assert_redirected_to admins_hospitals_path(context)
    follow_redirect!
    assert_response :ok
    assert_select "tbody tr", count: 1
    get edit_admins_hospital_path(rows.last, context)
    patch admins_hospital_path(rows.last, context), params: { revision: revision_of, hospital: attrs(rows.last, enabled: "false") }
    assert_redirected_to admins_hospitals_path(context)
    follow_redirect!
    assert_redirected_to admins_hospitals_path(context.except(:page))
    follow_redirect!
    assert_select "tbody tr", count: 20
    assert_select "input[name=q][value='末页院区']"
    assert_select "#location_id option[value=?][selected]", @city.id.to_s
    assert_select "input[name=status][value=enabled]"
    refute rows.last.reload.enabled?
  end

  test "archiving and restoring the only item on a filtered last page keep context and clamp" do
    rows = (1..21).map { |i| campus("归档分页 #{i}") }
    active = { q: "归档分页", status: "enabled", location_id: @city.id, page: 2 }
    last = rows.last
    get edit_admins_hospital_path(last, active)
    patch archive_admins_hospital_path(last, active), params: { revision: revision_of, directory_reason: "核对后归档" }
    assert_redirected_to admins_hospitals_path(active)
    follow_redirect!
    assert_redirected_to admins_hospitals_path(active.except(:page))
    assert last.reload.archived?
    rows.first(20).each { |row| row.update!(deleted_at: Time.current, enabled: false) }
    archived = active.merge(status: "archived")
    get edit_admins_hospital_path(last, archived)
    patch restore_admins_hospital_path(last, archived), params: { revision: revision_of("#transition-form"), directory_reason: "复核完成" }
    assert_redirected_to admins_hospitals_path(archived)
    follow_redirect!
    assert_redirected_to admins_hospitals_path(archived.except(:page))
    follow_redirect!
    assert_select "tbody tr", count: 20
    refute last.reload.archived?
    refute last.enabled?
    assert_equal %w[核对后归档 复核完成], Directory::Change.history("hospital", last).order(:id).map { |l| l.details["reason"] }
  end

  test "area detail and edit share current values and keep staff and settings separate" do
    context = { q: "杭州", status: "enabled", page: 2 }
    get admins_area_path(@city, context)
    assert_select "main .page-header a[href=?]", admins_areas_path(context), text: "返回列表"
    assert_select "main .page-header a[href=?]", edit_admins_area_path(@city, context), text: "编辑"
    assert_select "[data-directory-effective] .card-title", text: "杭州市"
    assert_select "[data-directory-effective] .admin-detail-field", count: 7
    assert_select "[data-directory-effective] + section.card .card-title", text: "服务人员"
    assert_select "[data-directory-effective] + section.card a[href*='/admins/takers']", count: 2
    get edit_admins_area_path(@city, context)
    assert_select "[data-directory-effective] .card-title", text: "杭州市"
    assert_select "[data-directory-effective] .admin-detail-field", count: 3
    assert_select "#entry-form .card-title", text: "开放设置"
    assert_select "#entry-form .row > .col-lg-4", count: 3
    assert_select "#entry-form [data-admin-submit]", count: 1
    assert_select "#entry-form a[href=?]", admins_areas_path(context), text: "取消"
  end

  test "L10 rejected default closure retains submitted fields while showing committed coverage and default" do
    token = area_revision(@city)
    patch admins_area_path(@city), params: { revision: token, area: { enabled: "false", sort: "-1", note: "未保存草稿" } }
    assert_response :unprocessable_content
    assert_select "[data-directory-effective]", text: /当前生效\s*已开放.*独立开放.*当前默认\s*是/m
    assert_select "#area_enabled_false[checked] + label", text: "关闭"
    assert_select "input#area_sort[value='-1']"
    assert_select "#sort-error"
    assert_select "#area_note", text: "未保存草稿"
    assert @city.reload.enabled?
    assert_equal @city.id, @config.reload.settings["default_area_id"]
    assert_empty Directory::Change.history("area", @city)
    assert_empty Directory::Change.history("default_area_id", @config)
  end

  test "L07 invalid point retry cannot create a new point or silently clear it" do
    token = hospital_revision
    payload = attrs(@hospital, longitude: "bad", latitude: "30.31", position_action: "select")
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: payload }
    assert_response :unprocessable_content
    assert_select "#longitude-error"
    assert_select "#hospital_position_action[value=invalid]"
    lng = css_select("#hospital_longitude").first["value"]
    lat = css_select("#hospital_latitude").first["value"]
    assert_equal [ "120.12", "30.28" ], [ lng, lat ]
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: payload.merge(longitude: lng, latitude: lat, position_action: "invalid") }
    assert_response :unprocessable_content
    assert_equal [ "120.12", "30.28" ], coordinates
    assert_empty Directory::Change.history("hospital", @hospital)

    patch admins_hospital_path(@hospital), params: { revision: token, hospital: payload.merge(longitude: "0", latitude: lat, position_action: "keep") }
    assert_response :unprocessable_content
    assert_equal [ "120.12", "30.28" ], coordinates
    assert_empty Directory::Change.history("hospital", @hospital)
  end

  test "valid draft coordinates survive other errors, keep and explicit clear are distinct" do
    token = hospital_revision
    selected = attrs(@hospital, name: "", longitude: "119.9876543", latitude: "30.9876543", position_action: "select")
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: selected }
    assert_response :unprocessable_content
    assert_select "#name-error"
    assert_select "#hospital_longitude[value='119.9876543']"
    assert_select "#hospital_latitude[value='30.9876543']"
    assert_select "#hospital_position_action[value=select]"
    assert_equal [ "120.12", "30.28" ], coordinates
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: selected.merge(name: "新名字") }
    assert_response :see_other
    assert_equal [ "119.9876543", "30.9876543" ], coordinates
    token = hospital_revision
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: attrs(@hospital, position_action: "keep", note: "不改坐标") }
    assert_response :see_other
    assert_equal [ "119.9876543", "30.9876543" ], coordinates
    token = hospital_revision
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: attrs(@hospital, longitude: "", latitude: "", position_action: "keep") }
    assert_response :unprocessable_content
    assert_equal [ "119.9876543", "30.9876543" ], coordinates
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: attrs(@hospital, longitude: "", latitude: "", position_action: "clear") }
    assert_response :see_other
    assert_equal [ nil, nil ], coordinates
  end

  test "an area move requires new address and location confirmation even with a valid point draft" do
    token = hospital_revision
    moved = attrs(@hospital, area_id: @other.id, address: "新区演示街", longitude: "120.23", latitude: "30.31", position_action: "select")
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: moved }
    assert_response :unprocessable_content
    assert_select "#area-error", text: /重新核对/
    assert_equal [ "120.12", "30.28" ], coordinates
    assert_equal @city.id, @hospital.area_id
    assert_select "#hospital_longitude[value='120.23']"
    patch admins_hospital_path(@hospital), params: { revision: token, hospital: moved.merge(location_confirmed: "1") }
    assert_response :see_other
    assert_equal [ "120.23", "30.31" ], coordinates
    assert_equal @other.id, @hospital.area_id
  end

  private

  def area(id, text, parent: nil)
    Area.create!(src: "correction", src_id: id, parent: parent, name: text, fullname: text, enabled: true)
  end

  def campus(name)
    Hospital.create!(area: @other, name: name, address: "示例路", enabled: true)
  end

  def attrs(record, **overrides)
    { name: record.name, address: record.address, area_id: record.area_id, enabled: record.enabled.to_s }.merge(overrides)
  end

  def revision_of(form = "#entry-form")
    css_select("#{form} input[name=revision]").first["value"]
  end

  def area_revision(area)
    get edit_admins_area_path(area)
    assert_response :ok
    revision_of
  end

  def hospital_revision
    get edit_admins_hospital_path(@hospital)
    assert_response :ok
    revision_of
  end

  def coordinates = [ @hospital.reload.longitude, @hospital.latitude ].map { |n| n&.to_s("F") }
end
