require "test_helper"

class BookingNoticeSettingsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  EVENTS = Directory::Change::NOTICE_EVENTS
  KEY = "notice_accepted"
  EVENT = "appointment.accepted"

  setup do
    @operator = create_authorized_admin!(username: "notice_operator", role: "operator")
    @admin = create_authorized_admin!(username: "notice_super")
    @desk = create_authorized_admin!(username: "notice_desk", role: "customer_service")
  end

  test "the only eight switches start off and an unchanged save creates no settings" do
    state = form(@operator)
    assert_equal Appointments::BuyerNotice::LABELS.keys.sort, EVENTS.values.sort
    assert_equal 8, EVENTS.size
    assert_select "#buyer-notices [role=radiogroup]", count: 8
    assert_select "#booking-settings-form [data-admin-submit]", count: 1
    assert_select "#buyer-notices input[value='0'][checked]", count: 8
    assert_select "#buyer-notices input[value='1'][checked]", count: 0
    assert_select "#buyer-notices", /未指定公众号、未绑定对应模板或下单人未关注/
    submit(state)
    assert_redirected_to admins_booking_settings_path
    assert_empty Setting.where(key: %w[notifications booking])
    submit(state, EVENTS.keys.index_with("1"))
    assert_redirected_to admins_booking_settings_path
    assert_equal EVENTS.values.index_with({ "enabled" => true }), events
    assert_empty Setting.where(key: "booking")
    assert_equal 8, changes.count
    assert changes.all? { |log| log.details["version"] == 1 && log.details["effective_at"].present? && log.actor_id == @operator.id }
    sign_in @desk
    get admins_booking_settings_path
    assert_response :ok
    assert_select "#buyer-notices .badge", text: "已开启", count: 8
    assert_select "#buyer-notices input, #booking-settings-form", count: 0
    submit(state, KEY => "1")
    assert_response :forbidden
  end

  test "only the exact event changes, material lead and unknown keys survive in either order" do
    setting = Setting.create!(key: "notifications", settings: { "retry_minutes" => [ 10 ], "events" => {
      "appointment.accepted_again" => { "enabled" => true }, "other.accepted" => { "enabled" => false },
      EVENT => { "tag" => "retained" }, Appointments::Materials::REMINDER => { "lead_minutes" => 25, "notes" => "keep" }
    } })
    original = setting.settings.deep_dup
    before = form(@operator)
    submit(before, KEY => "1", "notice_material_reminder" => "1")
    assert_redirected_to admins_booking_settings_path
    expected = original.deep_dup
    expected["events"][EVENT]["enabled"] = true
    expected["events"][Appointments::Materials::REMINDER]["enabled"] = true
    assert_equal expected, setting.reload.settings
    submit(before, "material_lead" => "15")
    assert_redirected_to admins_booking_settings_path
    expected["events"][Appointments::Materials::REMINDER]["lead_minutes"] = 15
    assert_equal expected, setting.reload.settings
    submit(form(@admin), "material_lead" => "20", "notice_material_reminder" => "0")
    assert_redirected_to admins_booking_settings_path
    expected["events"][Appointments::Materials::REMINDER].merge!("lead_minutes" => 20, "enabled" => false)
    assert_equal expected, setting.reload.settings
    assert_equal 20, Appointments::Materials.reminder_minutes
  end

  test "stale same-field versions including off-on-off conflict while independent edits merge" do
    mine = form(@operator)
    theirs = form(@admin)
    submit(theirs, KEY => "1")
    assert_redirected_to admins_booking_settings_path
    sign_in @operator
    submit(mine, KEY => "1", "notice_submitted" => "1")
    assert_response :unprocessable_content
    assert_select "[role=alert]", /已变化/
    refute events.key?("appointment.submitted")
    submit(mine, "notice_submitted" => "1")
    assert_redirected_to admins_booking_settings_path
    assert_equal true, events[EVENT]["enabled"]
    submit(form(@admin), KEY => "0")
    assert_redirected_to admins_booking_settings_path
    sign_in @operator
    submit(mine, KEY => "1")
    assert_response :unprocessable_content
    assert_equal false, events[EVENT]["enabled"]
    assert_equal true, events["appointment.submitted"]["enabled"]
    assert_equal [ 1, 2 ], changes.where(action: "directory.#{KEY}").order(:id).map { |log| log.details["version"] }
  end

  test "a malformed choice, unknown event, borrowed version or revoked operator cannot write" do
    state = form(@operator)
    [ "true", "", "2", "-1", "01", [ "1" ] ].each do |bad|
      submit(state, KEY => bad)
      assert_response :unprocessable_content
    end
    submit(state, "notice_invited" => "1", KEY => "1")
    assert_response :unprocessable_content
    substitute = state.deep_dup
    substitute[:tokens][KEY] = state[:tokens].fetch("notice_submitted")
    submit(substitute, KEY => "1")
    assert_response :unprocessable_content
    sign_in @admin
    submit(state, KEY => "1")
    assert_response :unprocessable_content
    sign_in @operator
    Setting.find_by!(key: "admin_user_access:#{@operator.id}").update!(settings: {})
    submit(state, KEY => "1")
    assert_response :forbidden
    assert_empty changes
    assert_empty Setting.where(key: "notifications")
  end

  test "a failed second audit rolls back the first switch and lead without touching other events" do
    state = form(@operator)
    orig = Log.method(:record!)
    seen = []
    Log.define_singleton_method(:record!) do |**attributes|
      seen << attributes[:action]
      raise ActiveRecord::RecordNotSaved if attributes[:action] == "directory.notice_submitted"
      orig.call(**attributes)
    end
    begin
      submit(state, KEY => "1", "notice_submitted" => "1", "material_lead" => "10")
    ensure
      Log.define_singleton_method(:record!, orig)
    end
    assert_response :unprocessable_content
    assert_equal %w[directory.material_lead directory.notice_accepted directory.notice_submitted], seen
    assert_empty changes
    assert_empty Setting.where(key: "notifications")
    assert_select "#booking_settings_notice_accepted_1[checked]"
  end

  test "an old client without switches can still save lead time and cannot reset choices" do
    submit(form(@operator), KEY => "1")
    state = form(@operator)
    state.each_value { |fields| fields.except!(*EVENTS.keys) }
    submit(state, "material_lead" => "12")
    assert_redirected_to admins_booking_settings_path
    assert_equal true, events[EVENT]["enabled"]
    assert_equal 12, Appointments::Materials.reminder_minutes
  end

  test "history through list, details and bookmarks requires the exact event and settings object" do
    booking = Setting.create!(key: "booking", settings: {})
    submit(form(@admin), KEY => "1", "material_lead" => "12")
    row = changes.sole
    lead = Log.find_by!(action: "directory.material_lead")
    notification = Setting.find_by!(key: "notifications")
    assert_equal notification.id, row.target_id
    bad = [ [ row.action, booking ], [ lead.action, booking ], [ "directory.complete_hours", notification ] ].map do |action, target|
      Log.record!(source: "admin", category: "settings", actor: @admin, action: action, target: target, details: row.details)
    end
    assert_equal [ row.id, lead.id ].sort, Log.directory_changes.ids.sort
    bad.each do |other|
      refute other.directory_change?
      assert_empty OperationLogDetails.for(other).rows
    end
    [ @operator, @admin ].each do |actor|
      sign_in actor
      get admins_booking_settings_path
      assert_response :ok
      assert_select "#booking-settings-form"
      bad.each do |other|
        get admins_operation_log_path(other)
        assert_response :not_found
      end
      get admins_operation_log_path(row)
      assert_response :ok
      assert_includes response.body, "服务人员已接单"
      assert_equal %w[关闭 开启], OperationLogDetails.for(row).rows.values_at("变更前", "变更后")
      [ row, lead ].each do |item|
        history = admins_directory_history_path(item.action.delete_prefix("directory."), target: notification.id)
        get history
        assert_redirected_to admins_operation_logs_path(operation: item.action, directory_target: notification.id)
        follow_redirect!
        assert_select "tbody td", text: "##{item.id}", count: 1
        get admins_directory_history_path(item.action.delete_prefix("directory."), target: booking.id)
        assert_response :not_found
      end
    end
    sign_in @desk
    get admins_booking_settings_path
    assert_response :ok
    assert_select "#booking-settings-readonly"
    get admins_operation_log_path(row)
    assert_response :not_found
    get admins_directory_history_path(KEY)
    assert_response :forbidden
  end

  private

  def form(actor)
    sign_in actor
    get admins_booking_settings_path
    assert_response :ok
    fields = %w[default_area_id hospital_enabled material_lead] + EVENTS.keys
    tokens = fields.to_h { |key| [ key, css_select("input[name='setting_token[#{key}]']").sole["value"] ] }
    values = EVENTS.keys.to_h { |key| [ key, css_select("#booking_settings_#{key} input[checked]").sole["value"] ] }
    { tokens: tokens, values: values.merge("default_area_id" => "", "hospital_enabled" => "0",
      "material_lead" => css_select("#booking_settings_material_lead").sole["value"].to_s) }
  end

  def submit(state, edits = {})
    patch admins_booking_settings_path, params: { booking_settings: state[:values].merge(edits), setting_token: state[:tokens] }
  end

  def changes = Log.where(action: EVENTS.keys.map { |name| "directory.#{name}" })
  def events = Setting.find_by!(key: "notifications").settings.fetch("events")
end
