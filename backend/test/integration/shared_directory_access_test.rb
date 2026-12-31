require "test_helper"

class SharedDirectoryAccessTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @a, @b = %w[a b].map { |key| App.create!(provider: "wechat", status: "active", appid: "directory_#{key}") }
    @area = Area.create!(src: "read", src_id: 330100, name: "杭州", fullname: "杭州市", enabled: true)
    @campus = Hospital.create!(area: @area, name: "示例医院东院区", address: "示例路", enabled: true)
    @booking = Setting.create!(key: "booking", settings: { default_area_id: @area.id, hospital_enabled: true })
  end

  test "operator assigned A reads the shared directory but not B users" do
    person = User.create!(platform: "wechat", nickname: "仅乙用户")
    UserApp.create!(app: @b, user: person, openid: "only_b")
    assign("operator", [ @a.id ])
    assert_directory_read_only
    get admins_user_path(person)
    assert_response :not_found
    get admins_users_path(app_id: @b.id)
    assert_response :not_found
    assert_revocation
  end

  test "support with A and B enumerated can read shared entries without global access" do
    assign("customer_service", [ @a.id, @b.id ])
    assert_directory_read_only
    assert_revocation
  end

  test "empty, mismatched, user-specific and non-mini-program grants do not unlock directory pages" do
    assign("operator", [ @a.id ])
    [ { app_ids: [] }, { user_ids: [] }, { role: "customer_service" }, { user_ids: [ 1 ] } ].each do |change|
      @grant.update!(settings: @scope.merge(change))
      assert_no_directory
    end
    @grant.update!(settings: @scope)
    @a.update!(status: "disabled")
    assert_no_directory
    official = App.create!(provider: "wechat", app_type: "official_account", status: "active", appid: "directory_official")
    @grant.update!(settings: @scope.merge(app_ids: [ official.id ]))
    assert_no_directory
  end

  test "a scoped super admin keeps the existing restriction" do
    assign("super_admin", [ @a.id ])
    assert_no_directory
  end

  private

  def assign(role, ids)
    @actor = Admin.create!(username: "directory_reader", role: role)
    @scope = { role: role, app_ids: ids, user_ids: "all" }
    @grant = Setting.create!(key: "admin_user_access:#{@actor.id}", settings: @scope)
    sign_in @actor
  end

  def menu_paths
    [ admins_areas_path, admins_hospitals_path, admins_booking_settings_path ]
  end

  def read_paths
    menu_paths + [ admins_buyer_notices_path, admins_area_path(@area), admins_hospital_path(@campus) ]
  end

  def assert_directory_read_only
    refute Admins::UserAccess.new(@actor).global?
    get admins_root_path
    assert_response :ok
    menu_paths.each { |path| assert_select "#sidebar-menu a[href=?]", path }
    read_paths.each do |path|
      get path
      assert_response :ok
      assert_select "#sidebar-menu [aria-current=page]", count: 1
      assert_select "#entry-form, #booking-settings-form, #buyer-notices-form, a[href*='/history'], main a[href*='/edit']", count: 0
      assert_select "a[href=?]", new_admins_hospital_path, count: 0
    end
    get admins_buyer_notices_path
    assert_select "#buyer-notices-readonly [role=radiogroup], #buyer-notices input, [data-template-choice]", count: 0
    assert_select "#buyer-notices-readonly", /适用于所有公众号/
    get admins_booking_settings_path
    assert_select "#booking-settings-readonly input[disabled][aria-label=默认地区][value=?]", @area.full_path
    assert_select "#booking-settings-readonly input[disabled][aria-label=小程序医院列表][value=已开启]"
    assert_equal [ admins_booking_settings_path, *%w[limits reminders records].map { |section| admins_booking_settings_path(section: section) },
      admins_buyer_notices_path ], css_select("nav[aria-label=业务设置] a").map { |a| a["href"] }
    get admins_area_options_path(q: "杭州")
    assert_response :ok
    assert_includes response.parsed_body.pluck("value"), @area.id.to_s
    get admins_hospitals_path(location_id: @area.id)
    assert_select "tbody", text: /示例医院东院区/
    [ edit_admins_area_path(@area), new_admins_hospital_path, edit_admins_hospital_path(@campus),
      admins_directory_history_path("area", target: @area.id), admins_directory_history_path("hospital", target: @campus.id),
      admins_directory_history_path("default_area_id"), admins_directory_history_path("hospital_enabled"),
      admins_booking_area_options_path, admins_administrators_path ].each do |path|
      get path
      assert_response :forbidden
    end
    assert_writes_denied
  end

  def assert_writes_denied
    assert_no_difference([ "Hospital.count", "Log.where(category: 'settings').count" ]) do
      post admins_hospitals_path, params: { hospital: { name: "无权新增" } }
      assert_response :forbidden
      [ admins_area_path(@area), admins_hospital_path(@campus), archive_admins_hospital_path(@campus),
        restore_admins_hospital_path(@campus), admins_booking_settings_path, admins_buyer_notices_path ].each do |path|
        patch path, params: { area: { enabled: false }, hospital: { enabled: false }, booking_settings: { hospital_enabled: "0" } }
        assert_response :forbidden
      end
    end
    assert @area.reload.enabled?
    assert @campus.reload.enabled?
    assert @booking.reload.settings["hospital_enabled"]
  end

  def assert_revocation
    @grant.destroy!
    assert_no_directory
    assert_writes_denied
    @actor.update!(enabled: false)
    get admins_areas_path
    assert_redirected_to new_admin_session_path
  end

  def assert_no_directory
    get admins_root_path
    assert_response :ok
    menu_paths.each { |path| assert_select "#sidebar-menu a[href=?]", path, count: 0 }
    get admins_buyer_notices_path
    assert_response :forbidden
    (read_paths + [ admins_area_options_path ]).each do |path|
      get path, params: { app_id: @a.id }
      assert_response :forbidden
    end
  end
end
