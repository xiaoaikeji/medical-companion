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

  test "all buyer switches start off and an unchanged save creates no settings" do
    state = form(@operator)
    assert_equal Appointments::BuyerNotice::LABELS.keys.sort, EVENTS.values.sort
    assert_equal %w[accepted material_needed material_reminder submitted change_proposed change_applied
      exit_approved exit_rejected paid started completed proposed booking_reminder refund_requested refund_succeeded refund_failed].map { |key| "appointment.#{key}" }, EVENTS.values
    assert_select "#buyer-notices [role=radiogroup]", count: EVENTS.size
    assert_select "#buyer-notices-form [data-admin-submit]", count: 1
    assert_select "#buyer-notices input[value='0'][checked]", count: EVENTS.size
    assert_select "#buyer-notices input[value='1'][checked]", count: 0
    help = css_select("#buyer-notices-form > .card-header button[data-bs-toggle=tooltip]").sole["title"]
    assert_match(/下单小程序指定的公众号只提醒下单人，代家人预约也一样/, help)
    assert_match(/未指定公众号、未绑定模板或下单人未关注时不发/, help)
    assert_match(/重新开启只提醒新事项.*重要性只影响新提醒的跟进，不决定是否发送/, help)
    assert_match(/重试用尽仍失败或发送结果不明时，客服在共享待办跟进/, help)
    assert_select "#buyer-notices > p", count: 0
    assert_select "#buyer-notices-title + .settings-row", /服务人员已接单/
    submit(state)
    assert_redirected_to admins_buyer_notices_path
    assert_empty Setting.where(key: %w[notifications booking])
    submit(state, EVENTS.keys.index_with("1"))
    assert_redirected_to admins_buyer_notices_path
    assert_equal EVENTS.values.index_with({ "enabled" => true }), events
    assert_empty Setting.where(key: "booking")
    assert_equal EVENTS.size, changes.count
    assert changes.all? { |log| log.details["version"] == 1 && log.details["effective_at"].present? && log.actor_id == @operator.id }
    sign_in @desk
    get admins_buyer_notices_path
    assert_response :ok
    assert_select "#buyer-notices .badge", text: "已开启", count: EVENTS.size
    assert_select "#buyer-notices input, #buyer-notices-form", count: 0
    submit(state, KEY => "1")
    assert_response :forbidden
  end

  test "a previous eight-event form cannot reset new switches or their importance" do
    old = reminder_form(@operator)
    %w[paid started completed proposed booking_reminder refund_requested refund_succeeded refund_failed].each do |name|
      %i[values tokens].each { |key| old[key].delete("notice_#{name}") }
      %i[rule proof].each { |key| old[key].delete("notice_important_#{name}") }
    end
    assert_equal 8, old[:values].size
    save_reminders(reminder_form(@operator), { "notice_important_completed" => "important" }, "notice_completed" => "1")
    assert_redirected_to admins_buyer_notices_path
    save_reminders(old, {}, KEY => "1")
    assert_redirected_to admins_buyer_notices_path
    assert_equal true, events.dig(EVENT, "enabled")
    assert_equal true, events.dig("appointment.completed", "enabled")
    assert_equal true, RULES.importance("appointment.completed").fetch("important")
    assert_empty Notification.all
  end

  test "the previous thirteen switches and importance fields cannot overwrite a new refund rule" do
    old = reminder_form(@operator)
    %w[refund_requested refund_succeeded refund_failed].each do |name|
      %i[values tokens].each { |key| old[key].delete("notice_#{name}") }
      %i[rule proof].each { |key| old[key].delete("notice_important_#{name}") }
    end
    assert_equal 13, old[:values].size
    save_reminders(reminder_form(@operator), { "notice_important_refund_succeeded" => "important" }, "notice_refund_succeeded" => "1")
    assert_redirected_to admins_buyer_notices_path
    save_reminders(old, {}, KEY => "1")
    assert_redirected_to admins_buyer_notices_path
    assert_equal true, events.dig("appointment.refund_succeeded", "enabled")
    assert_equal true, RULES.importance("appointment.refund_succeeded").fetch("important")
    assert_equal true, events.dig(EVENT, "enabled")
    assert_empty Notification.all
  end

  test "only the exact event changes, material lead and unknown keys survive in either order" do
    setting = Setting.create!(key: "notifications", settings: { "retry_minutes" => [ 10 ], "events" => {
      "appointment.accepted_again" => { "enabled" => true }, "other.accepted" => { "enabled" => false },
      EVENT => { "tag" => "retained" }, Appointments::Materials::REMINDER => { "lead_minutes" => 25, "notes" => "keep" }
    } })
    original = setting.settings.deep_dup
    before = form(@operator)
    submit(before, KEY => "1", "notice_material_reminder" => "1")
    assert_redirected_to admins_buyer_notices_path
    expected = original.deep_dup
    expected["events"][EVENT]["enabled"] = true
    expected["events"][Appointments::Materials::REMINDER]["enabled"] = true
    assert_equal expected, setting.reload.settings
    save_lead("15")
    assert_redirected_to admins_booking_settings_path(section: "reminders")
    expected["events"][Appointments::Materials::REMINDER]["lead_minutes"] = 15
    assert_equal expected, setting.reload.settings
    save_lead("20")
    assert_redirected_to admins_booking_settings_path(section: "reminders")
    submit(form(@admin), "notice_material_reminder" => "0")
    assert_redirected_to admins_buyer_notices_path
    expected["events"][Appointments::Materials::REMINDER].merge!("lead_minutes" => 20, "enabled" => false)
    assert_equal expected, setting.reload.settings
    assert_equal 20, Appointments::Materials.reminder_minutes
  end

  test "stale same-field versions including off-on-off conflict while independent edits merge" do
    mine = form(@operator)
    theirs = form(@admin)
    submit(theirs, KEY => "1")
    assert_redirected_to admins_buyer_notices_path
    sign_in @operator
    submit(mine, KEY => "1", "notice_submitted" => "1")
    assert_response :unprocessable_content
    assert_select "[role=alert]", /已变化/
    refute events.key?("appointment.submitted")
    submit(mine, "notice_submitted" => "1")
    assert_redirected_to admins_buyer_notices_path
    assert_equal true, events[EVENT]["enabled"]
    submit(form(@admin), KEY => "0")
    assert_redirected_to admins_buyer_notices_path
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

  test "a failed second audit rolls back the first switch without touching other events" do
    state = form(@operator)
    orig = Log.method(:record!)
    seen = []
    Log.define_singleton_method(:record!) do |**attributes|
      seen << attributes[:action]
      raise ActiveRecord::RecordNotSaved if attributes[:action] == "directory.notice_submitted"
      orig.call(**attributes)
    end
    begin
      submit(state, KEY => "1", "notice_submitted" => "1")
    ensure
      Log.define_singleton_method(:record!, orig)
    end
    assert_response :unprocessable_content
    assert_equal %w[directory.notice_accepted directory.notice_submitted], seen
    assert_empty changes
    assert_empty Setting.where(key: "notifications")
    assert_select "#buyer_rule_notice_accepted_1[checked]"
  end

  test "an old client without switches can still save lead time and cannot reset choices" do
    submit(form(@operator), KEY => "1")
    save_lead("12", { KEY => "0" })
    assert_response :unprocessable_content
    refute_includes response.body, 'id="buyer-notices"'
    assert_nil Appointments::Materials.reminder_minutes
    save_lead("12", {}, buyer_rule: { IMPORTANT => "important" })
    assert_response :unprocessable_content
    assert_nil RULES.importance(EVENT)
    save_lead("12")
    assert_redirected_to admins_booking_settings_path(section: "reminders")
    assert_equal true, events[EVENT]["enabled"]
    assert_equal 12, Appointments::Materials.reminder_minutes
  end

  test "history through list, details and bookmarks requires the exact event and settings object" do
    booking = Setting.create!(key: "booking", settings: {})
    submit(form(@admin), KEY => "1")
    save_lead("12")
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

  RULES = Directory::BuyerNoticeRules

  test "buyer notice policy has no defaults, ranks only buyer events and does not enable them" do
    initial = RULES.read(actor: @operator)
    assert_equal (EVENTS.values + [ "retry_minutes" ]).sort, initial.keys.sort
    assert initial.values.all? { |rule| rule.status == :unset && rule.value.nil? && rule.token.present? }
    assert_nil initial["retry_minutes"].retry_limit
    assert_empty Setting.where(key: %w[notifications booking])
    edits = EVENTS.values.index_with(true).merge("retry_minutes" => [ 7, 2, 7 ])
    assert_no_difference("Notification.count") { publish_rules(@operator, initial, edits) }
    record = Setting.find_by!(key: "notifications")
    assert_equal({ "buyer_importance" => EVENTS.values.index_with(true), "retry_minutes" => [ 7, 2, 7 ] }, record.settings)
    refute Setting.exists?(key: "booking")
    assert_equal EVENTS.size + 1, Log.directory_changes.count
    rules = RULES.read(actor: @desk)
    assert rules.values.all? { |rule| rule.published? && rule.version == 1 && rule.effective_at.present? && !rule.token }
    assert_equal 3, rules["retry_minutes"].retry_limit
    assert_equal [ 7, 2, 7 ], rules["retry_minutes"].value
    assert rules.fetch(EVENT).value
    before = RULES.read(actor: @admin)
    assert_no_difference("Log.count") { publish_rules(@admin, before, edits) }
    publish_rules(@admin, before, EVENT => false, "retry_minutes" => [])
    current = RULES.read(actor: @operator)
    assert_equal false, current.fetch(EVENT).value
    assert_equal true, current["appointment.submitted"].value
    assert_equal 0, current.fetch("retry_minutes").retry_limit
    assert_equal 2, current.fetch("retry_minutes").version
    assert_equal 2, current.fetch(EVENT).version
    assert_nil record.reload.settings["events"]
  end

  test "buyer notice policy preserves reserved values until explicitly published and verifies each history" do
    data = { "events" => { EVENT => { "enabled" => true, "templates" => { "unrelated" => "keep" } },
      Appointments::Materials::REMINDER => { "lead_minutes" => 30 } }, "retry_minutes" => [ 12 ],
      "buyer_importance" => { "other" => false, EVENT => true }, "reserved" => "keep" }
    record = Setting.create!(key: "notifications", settings: data)
    state = RULES.read(actor: @admin)
    assert_equal :unpublished, state.fetch(EVENT).status
    assert_nil state.fetch(EVENT).value
    assert_nil state.fetch("retry_minutes").retry_limit
    publish_rules(@admin, state, EVENT => true, "retry_minutes" => [ 12 ])
    assert_equal data, record.reload.settings
    assert_equal 1, RULES.read(actor: @desk).fetch("retry_minutes").retry_limit
    assert_equal 2, Log.directory_changes.count
    record.update!(settings: data.merge("retry_minutes" => [ 6 ]))
    assert_nil RULES.read(actor: @desk).fetch("retry_minutes").value
    record.update!(settings: data.merge("retry_minutes" => "secret", "buyer_importance" => { EVENT => "invalid" }))
    bad = RULES.read(actor: @operator)
    assert_equal :invalid, bad.fetch(EVENT).status
    assert_nil bad.fetch("retry_minutes").token
    refute_includes bad.inspect, "secret"
    assert_raises(Directory::Change::Conflict) { publish_rules(@admin, state, EVENT => true) }
    assert_equal "secret", record.reload.settings["retry_minutes"]
  end

  test "buyer notice policy merges independent edits but rejects stale versions or borrowed tokens" do
    before = RULES.read(actor: @operator)
    other = RULES.read(actor: @admin)
    switches = form(@operator)
    publish_rules(@admin, other, EVENT => true)
    save_lead("21")
    assert_redirected_to admins_booking_settings_path(section: "reminders")
    submit(switches, KEY => "1")
    assert_redirected_to admins_buyer_notices_path
    publish_rules(@operator, before, "appointment.submitted" => false, "retry_minutes" => [ 9 ])
    assert_equal true, events[EVENT]["enabled"]
    assert_equal 21, events.dig(Appointments::Materials::REMINDER, "lead_minutes")
    assert_equal true, RULES.read(actor: @desk).fetch(EVENT).value
    stale = RULES.read(actor: @operator)
    publish_rules(@admin, RULES.read(actor: @admin), EVENT => false)
    publish_rules(@admin, RULES.read(actor: @admin), EVENT => true)
    assert_raises(Directory::Change::Conflict) { publish_rules(@operator, stale, "retry_minutes" => [], EVENT => false) }
    assert_equal [ 9 ], RULES.read(actor: @desk).fetch("retry_minutes").value
    current = RULES.read(actor: @operator)
    assert_raises(Directory::Change::Conflict) { publish_rules(@admin, current, EVENT => false) }
    swapped = current.merge(EVENT => current.fetch("appointment.submitted"))
    assert_raises(Directory::Change::Conflict) { publish_rules(@operator, swapped, EVENT => false) }
    assert_equal 3, RULES.read(actor: @desk).fetch(EVENT).version
  end

  test "buyer notice policy rejects unsupported input and rechecks actor grants" do
    state = RULES.read(actor: @operator)
    [ nil, true, "7", [ -1 ], [ "5" ], [ 1.5 ], [ 0 ], [ nil ], {} ].each do |bad|
      assert_raises(Directory::Change::Conflict) { publish_rules(@operator, state, EVENT => true, "retry_minutes" => bad) }
    end
    [ "false", 0, nil, {}, [] ].each do |bad|
      assert_raises(Directory::Change::Conflict) { publish_rules(@operator, state, EVENT => bad) }
    end
    assert_raises(Directory::Change::Conflict) do
      RULES.publish!(actor: @operator, edits: { "appointment.invited" => { token: state[EVENT].token, value: true } })
    end
    assert_raises(Directory::Change::Denied) { publish_rules(@desk, state, EVENT => true) }
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => []))
    assert_raises(Directory::Change::Denied) { publish_rules(@operator, state, EVENT => true) }
    assert_raises(Directory::Change::Denied) { RULES.read(actor: @operator) }
    assert_empty Setting.where(key: %w[notifications booking])
    assert_empty Log.directory_changes
  end

  test "buyer notice policy rolls back both fields when the second history write fails" do
    state = RULES.read(actor: @operator)
    original = Log.method(:record!)
    Log.define_singleton_method(:record!) do |**attributes|
      raise ActiveRecord::RecordNotSaved if attributes[:action] == "directory.notice_retry_minutes"
      original.call(**attributes)
    end
    begin
      assert_raises(ActiveRecord::RecordNotSaved) { publish_rules(@operator, state, EVENT => true, "retry_minutes" => [ 8 ]) }
    ensure
      Log.define_singleton_method(:record!, original)
    end
    assert_empty Log.directory_changes
    assert_empty Setting.where(key: %w[notifications booking])
  end

  test "buyer notice policy audit identifies the rule and exact setting and hides unsafe data" do
    record = Setting.create!(key: "notifications", settings: { "retry_minutes" => [ 12 ] })
    publish_rules(@operator, RULES.read(actor: @operator), EVENT => false, "retry_minutes" => [ 8, 4 ])
    priority, retry_log = Log.directory_changes.order(:id).to_a
    assert_equal [ "未设置", "普通" ], OperationLogDetails.for(priority).rows.values_at("变更前", "变更后")
    assert_equal [ "未发布（最多重试 1 次，依次间隔 12 分钟）", "最多重试 2 次，依次间隔 8 分钟、4 分钟" ],
      OperationLogDetails.for(retry_log).rows.values_at("变更前", "变更后")
    sign_in @admin
    get admins_operation_log_path(priority)
    assert_response :ok
    assert_includes response.body, "服务人员已接单"
    get admins_directory_history_path("notice_retry_minutes", target: record.id)
    follow_redirect!
    assert_select "tbody td", text: "##{retry_log.id}", count: 1
    invalid = Log.record!(category: "settings", actor: @admin, target: record, action: retry_log.action,
      details: { version: 2, before: {}, after: { notice_retry_minutes: [ "secret" ] } })
    refute_includes OperationLogDetails.for(invalid).rows.inspect, "secret"
    assert_nil RULES.read(actor: @desk).fetch("retry_minutes").value
    reset!
    sign_in @desk
    get admins_booking_settings_path
    assert_select "#booking-settings-readonly"
    get admins_operation_log_path(priority)
    assert_response :not_found
    get admins_directory_history_path("notice_retry_minutes")
    assert_response :forbidden
  end

  IMPORTANT = "notice_important_accepted"
  INTERVALS = "notice_retry_minutes"

  test "buyer reminder fields save importance and ordered minutes in the existing form without enabling anything" do
    first = reminder_form(@operator)
    assert_select "#buyer-notices select", count: EVENTS.size
    assert_select "#buyer-notices select option[selected]", text: "未设置", count: EVENTS.size
    save_reminders(first, {})
    assert_redirected_to admins_buyer_notices_path
    assert_not Setting.exists?(key: "notifications")
    save_reminders(first, IMPORTANT => "important", INTERVALS => "9， 2,9")
    assert_redirected_to admins_buyer_notices_path
    data = Setting.find_by!(key: "notifications").settings
    assert_equal({ "buyer_importance" => { EVENT => true }, "retry_minutes" => [ 9, 2, 9 ] }, data)
    second = reminder_form(@operator)
    assert_equal "important", second[:rule][IMPORTANT]
    assert_equal "9，2，9", second[:rule][INTERVALS]
    assert_select "#buyer-notices", /暂停自动重试/
    save_reminders(second, IMPORTANT => "ordinary", INTERVALS => "0")
    assert_redirected_to admins_buyer_notices_path
    assert_empty Notification.all
    sign_in @desk
    get admins_buyer_notices_path
    assert_response :ok
    assert_select "#buyer-notices", /不重试/
    assert_select "#buyer-notices", /普通/
    assert_select "#buyer-notices input, #buyer-notices select", count: 0
    save_reminders(second, IMPORTANT => "important")
    assert_response :forbidden
  end

  test "buyer reminder fields preserve unrelated concurrent edits but reject stale, mixed and revoked forms" do
    first = reminder_form(@operator)
    second = reminder_form(@admin)
    save_reminders(second, INTERVALS => "3")
    assert_redirected_to admins_buyer_notices_path
    sign_in @operator
    save_reminders(first, IMPORTANT => "important")
    assert_redirected_to admins_buyer_notices_path
    save_reminders(first, { INTERVALS => "4" }, KEY => "1")
    assert_response :unprocessable_content
    assert_select "#buyer_rule_notice_retry_minutes[value='4']"
    assert_select "#buyer_rule_notice_accepted_1[checked]"
    save_reminders(second, INTERVALS => "0")
    assert_response :unprocessable_content
    data = Setting.find_by!(key: "notifications").settings
    assert_equal({ "buyer_importance" => { EVENT => true }, "retry_minutes" => [ 3 ] }, data)
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => []))
    save_reminders(first, IMPORTANT => "ordinary")
    assert_response :forbidden
  end

  test "buyer reminder fields reject ambiguous minutes and never publish reserved or malformed data on an unrelated edit" do
    record = Setting.create!(key: "notifications", settings: { retry_minutes: [ 9 ], buyer_importance: { EVENT => true } })
    page = reminder_form(@admin)
    assert_select "#buyer-notices", /原值未发布/
    assert_equal "", page[:rule][INTERVALS]
    assert_equal "unset", page[:rule][IMPORTANT]
    [ "1,0", "1.5", "3,", "8,,2", "-2" ].each do |bad|
      save_reminders(page, { INTERVALS => bad }, KEY => "1")
      assert_response :unprocessable_content
    end
    save_reminders(page, {}, KEY => "1")
    assert_redirected_to admins_buyer_notices_path
    assert_nil RULES.retry_schedule
    assert_nil RULES.importance(EVENT)
    record.reload.update!(settings: record.settings.merge("retry_minutes" => "hidden"))
    form(@admin)
    assert_select "#buyer-notices", /原值待核实/
    assert_select "#buyer_rule_notice_retry_minutes", count: 0
    refute_includes css_select("#buyer-notices").sole.text, "hidden"
  end

  private

  def reminder_form(actor)
    state = form(actor)
    keys = RULES::FIELDS.keys
    state[:proof] = keys.to_h { |key| [ key, css_select("input[name='buyer_token[#{key}]']").sole["value"] ] }
    state[:rule] = keys.to_h { |key| [ key, css_select("#buyer_rule_#{key} option[selected], input#buyer_rule_#{key}").sole["value"].to_s ] }
    state
  end

  def save_reminders(page, rules, switches = {})
    patch admins_buyer_notices_path, params: { buyer_rule: page[:values].merge(switches).merge(page[:rule]).merge(rules),
      buyer_token: page[:tokens].merge(page[:proof]) }
  end

  def publish_rules(actor, state, values)
    edits = values.to_h { |key, value| [ key, { value: value, token: state.fetch(key).token } ] }
    RULES.publish!(actor: actor, edits: edits)
  end

  def form(actor)
    sign_in actor
    get admins_buyer_notices_path
    assert_response :ok
    tokens = EVENTS.keys.to_h { |key| [ key, css_select("input[name='buyer_token[#{key}]']").sole["value"] ] }
    values = EVENTS.keys.to_h { |key| [ key, css_select("#buyer_rule_#{key} input[checked]").sole["value"] ] }
    { tokens: tokens, values: values }
  end

  def submit(state, edits = {})
    patch admins_buyer_notices_path, params: { buyer_rule: state[:values].merge(edits), buyer_token: state[:tokens] }
  end

  def save_lead(minutes, extra = {}, **other)
    page = admins_booking_settings_path(section: "reminders")
    get admins_booking_settings_path(section: "reminders", anchor: "buyer-notices")
    assert_response :ok
    assert_select "#buyer-notices, [name*='notice_'], [name^=buyer_rule], [name^=buyer_token]", count: 0
    assert_select "#booking_settings_material_lead"
    tokens = %w[material_lead].to_h do |key|
      [ key, css_select("input[name='setting_token[#{key}]']").sole["value"] ]
    end
    patch page, params: { booking_settings: { material_lead: minutes }.merge(extra), setting_token: tokens }.merge(other)
  end

  def changes = Log.where(action: EVENTS.keys.map { |name| "directory.#{name}" })
  def events = Setting.find_by!(key: "notifications").settings.fetch("events")
end
