require "test_helper"

class BookingSettingsFlowTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @writer = create_authorized_admin!(username: "booking_writer", role: "operator")
    @peer = create_authorized_admin!(username: "booking_peer", role: "operator")
    @desk = create_authorized_admin!(username: "booking_desk", role: "customer_service")
    @city = place(330100, "杭州市")
    @other = place(360100, "南昌市")
    @west = place(330106, "西湖区", parent: @city)
    @east = place(330102, "上城区", parent: @city, enabled: false)
    @nw = place(360103, "西湖区", parent: @other)
    @campus = Hospital.create!(area: @east, name: "样例医院", address: "示例街", enabled: true)
    @config = Setting.create!(key: "booking", settings: {
      default_area_id: @city.id, hospital_enabled: true, verify_mobile: false, max_days: 0
    })
  end

  test "settings keep instructions in the field tooltip and use the reminder entry for the current role" do
    sign_in @writer
    get admins_review_settings_path
    assert_select "#review_rules_low_stars[aria-describedby=review_rules_low_stars_unit]"
    assert_select "form.settings-sheet .form-hint, #review_rules_low_stars_hint", count: 0
    assert_select "button[data-bs-toggle=tooltip][aria-label='查看差评提醒星级说明']" do |buttons|
      assert_match(/1 至 5 星.*该星级及以下.*不自动退款或暂停结算/, buttons.sole["title"])
    end

    get admins_buyer_notices_path
    assert_select "#retry-help", count: 0
    assert_select "#buyer-notices button[data-bs-toggle=tooltip][title*='不重试填 0']"

    { @writer => "订单提醒", create_authorized_admin!(username: "booking_owner") => "微信模板绑定" }.each do |actor, entry|
      sign_in actor
      get admins_booking_settings_path
      assert_select "#booking-max-days-hint", count: 0
      assert_select "#booking_settings_max_days[placeholder='留空会暂停新预约']"
      get admins_booking_settings_path(section: "reminders")
      assert_select "#booking-leads-hint", count: 0
      assert_select "#booking-settings-form button[title*='多个时间用逗号分隔'][title*='#{entry}']"
    end
  end

  test "invalid review and complaint settings identify only the rejected field and keep other drafts" do
    sign_in @writer
    [
      [ admins_review_settings_path, :review_rules, Appointments::ReviewRules ],
      [ admins_complaint_settings_path, :complaint_rules, Appointments::ComplaintRules ]
    ].each do |path, scope, rules|
      values = rules::DEFAULTS.transform_values(&:to_s).merge(revision: rules.version(nil))
      rules::DEFAULTS.each_key do |field|
        invalid = field == "low_stars" ? "6" : "0"
        patch path, params: { scope => values.merge(field => invalid) }
        assert_response :unprocessable_content
        assert_select "form[data-settings-error-focus][data-unsaved=true] input.is-invalid", count: 1
        id = "#{scope}_#{field}"
        assert_select "##{id}[aria-invalid=true][value=?]", invalid
        assert_select "##{id}[aria-describedby=?]", "#{id}_unit #{id}_hint"
        assert_select "##{id}_hint.invalid-feedback", text: (field == "low_stars" ? "差评提醒请填写 1 至 5 星" : "请填写正整数")
        (rules::DEFAULTS.keys - [ field ]).each do |other|
          assert_select "##{scope}_#{other}[value=?]", values[other]
        end
      end
      patch path, params: { scope => values.merge(revision: "stale") }
      assert_response :unprocessable_content
      assert_select ".alert", text: /设置已更新/
      assert_select "input.is-invalid", count: 0
    end
    assert_nil Setting.find_by(key: "reviews")
  end

  test "a signed reminder field must be submitted, while older forms omit both value and token" do
    state = form(@writer)
    assert_equal "1440，60", state[:values].delete("booking_leads")
    submit(state, "complete_hours" => "12")
    assert_response :unprocessable_content
    assert_includes response.body, "表单不完整或已失效"
    assert_nil settings["complete_hours"]
    state[:tokens].delete("booking_leads")
    submit(state, "complete_hours" => "12")
    assert_redirected_to admins_booking_settings_path
    assert_equal 12, settings["complete_hours"]
    assert_not Log.exists?(action: "directory.booking_leads")
  end

  test "confirmation hours have their own permission, version and history" do
    state = form(@writer)
    assert_equal "24", state[:values]["complete_hours"]
    submit(state, "complete_hours" => "0")
    assert_response :unprocessable_content
    submit(state, "complete_hours" => "12")
    assert_redirected_to admins_booking_settings_path
    assert_equal 12, settings["complete_hours"]
    assert_equal "12 小时", OperationLogDetails.for(Log.find_by!(action: "directory.complete_hours")).rows["变更后"]
    submit(state, "complete_hours" => "8")
    assert_response :unprocessable_content
    sign_in @desk
    get admins_booking_settings_path(section: "limits")
    assert_select "#booking_settings_complete_hours", count: 0
    submit(state, "complete_hours" => "4")
    assert_response :forbidden
  end

  test "material deadlines and reminder lead have separate storage, history and stale edit protection" do
    state = form(@writer)
    assert_equal [ "", "" ], state[:values].values_at("material_minutes", "material_lead")
    submit(state, "material_minutes" => "0", "material_lead" => "5")
    assert_response :unprocessable_content
    assert_nil Appointments::Materials.reminder_minutes
    submit(state, "material_minutes" => "90", "material_lead" => "20")
    assert_redirected_to admins_booking_settings_path
    assert_equal 90, settings["material_minutes"]
    assert_equal 20, Appointments::Materials.reminder_minutes
    assert_equal [ [ nil, 90, 1 ] ], values("material_minutes")
    assert_equal "20 分钟", OperationLogDetails.for(Log.find_by!(action: "directory.material_lead")).rows["变更后"]
    submit(state, "material_lead" => "7")
    assert_response :unprocessable_content
    assert_equal 20, Appointments::Materials.reminder_minutes
    sign_in @desk
    get admins_booking_settings_path(section: "reminders")
    assert_select "input#booking_settings_material_lead", count: 0
    assert_includes response.body, "90 分钟"
    submit(state, "material_minutes" => "100")
    assert_response :forbidden
  end

  test "absence wait is versioned, positive and read only for customer service" do
    state = form(@writer)
    assert_equal "30", state[:values]["wait_minutes"]
    submit(state, "wait_minutes" => "0")
    assert_response :unprocessable_content
    submit(state, "wait_minutes" => "45")
    assert_redirected_to admins_booking_settings_path
    submit(state, "wait_minutes" => "25")
    assert_response :unprocessable_content
    assert_equal [ [ 30, 45, 1 ] ], values("wait_minutes")
    sign_in @desk
    get admins_booking_settings_path(section: "limits")
    assert_readonly "失联等待时长", "45 分钟"
    submit(state, "wait_minutes" => "20")
    assert_response :forbidden
  end

  test "acceptance minutes are positive, separately versioned and only editable by operations" do
    state = form(@writer)
    assert_equal "15", state[:values]["accept_minutes"]
    submit(state, "accept_minutes" => "0")
    assert_response :unprocessable_content
    submit(state, "accept_minutes" => "8")
    assert_redirected_to admins_booking_settings_path
    submit(state, "accept_minutes" => "18")
    assert_response :unprocessable_content
    assert_equal [ [ 15, 8, 1 ] ], values("accept_minutes")
    assert_equal 15, Directory.payment_minutes
    sign_in @desk
    get admins_booking_settings_path(section: "limits")
    assert_readonly "接单时限", "8 分钟"
    submit(state, "accept_minutes" => "20")
    assert_response :forbidden
    assert_equal 8, Directory.accept_minutes
  end

  test "only appointment settings edits global defaults and openings, clerk only sees effective values" do
    state = form(@writer)
    Directory::SettingsForm::SECTIONS.each do |section, (title, fields)|
      get booking_page(section)
      assert_response :ok
      assert_single_card title
      assert_select "form#booking-settings-form.card.settings-sheet[action=?]", admins_booking_settings_path(section: section)
      assert_equal fields, submitted_fields
      assert_equal fields.sort, css_select("#booking-settings-form input[name^='setting_token[']").map { |input| input["name"][/\[(.+)\]/, 1] }.sort
      assert_select "#booking-settings-form > .card-footer [data-admin-submit]", count: 1
      assert_select "#booking-settings-form [data-admin-submit]", count: 1
      assert_select "#booking-settings-form a[href*='/history']", count: 0
      assert_select "#sidebar-menu .dropdown-item[aria-current=page]", text: "业务设置"
    end
    get admins_booking_settings_path
    assert_select "#booking-settings-form #booking_settings_hospital_enabled_1[checked]", count: 1
    assert_select "#booking-settings-form .input-group > #booking_settings_default_area_id + button[type=button][data-clear-directory]", text: /清空/
    assert_select "#booking-settings-form .input-group > #booking_settings_max_days + .input-group-text", text: "天"
    [ admins_areas_path, admins_hospitals_path ].each do |path|
      get path
      assert_response :ok
      assert_select "#directory-setting, #booking-settings-form, [data-admin-submit]", count: 0
      assert_select "a[href*='/history']", count: 0
    end
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path("/admins/directory/default_area_id", method: :patch)
    end

    sign_in @desk
    Directory::SettingsForm::SECTIONS.each do |section, (title, fields)|
      get booking_page(section)
      assert_response :ok
      assert_single_card title
      assert_select "#booking-settings-readonly.card.settings-sheet .settings-row", count: fields.size
      assert_select "#booking-settings-readonly input:not([disabled]), #booking-settings-readonly select, #booking-settings-readonly textarea", count: 0
      assert_select "#booking-settings-form, #booking-settings-readonly [data-admin-submit], #booking-settings-readonly a, .card-footer", count: 0
      assert_select "nav[aria-label=业务设置] a", count: 5
      patch admins_booking_settings_path(section: section), params: { booking_settings: state[:values].slice(*fields), setting_token: state[:tokens] }
      assert_response :forbidden
    end
    get admins_booking_settings_path
    assert_readonly "默认地区", @city.full_path
    assert_readonly "小程序医院列表", "已开启"
    get admins_booking_area_options_path(q: "杭州市")
    assert_response :forbidden
    get admins_directory_history_path("default_area_id")
    assert_response :forbidden
    submit(state, "default_area_id" => @other.id.to_s)
    assert_response :forbidden
    assert_equal @city.id, settings["default_area_id"]
  end

  test "a page saves only its own settings, returns to itself and records its own history" do
    state = form(@writer)
    path = admins_booking_settings_path(section: "limits")
    everything = state[:values].merge("payment_minutes" => "25", "patient_limit" => "3", "default_area_id" => @other.id.to_s)

    patch path, params: { booking_settings: everything, setting_token: state[:tokens] }

    assert_redirected_to path
    assert_equal 25, settings["payment_minutes"]
    assert_equal @city.id, settings["default_area_id"]
    assert_not settings.key?("patient_limit")
    assert_equal %w[directory.payment_minutes], Log.where(category: "settings").pluck(:action)

    { "conditions" => [ "max_days", "7" ], "reminders" => [ "material_minutes", "90" ], "records" => [ "patient_limit", "12" ] }.each do |section, (field, value)|
      fields = Directory::SettingsForm::SECTIONS.fetch(section).last
      patch admins_booking_settings_path(section: section),
        params: { booking_settings: state[:values].slice(*fields).merge(field => value), setting_token: state[:tokens].slice(*fields) }
      assert_redirected_to booking_page(section)
      assert_equal value.to_i, settings[field]
    end
  end

  test "a rejected or stale page save stays on its card with the draft" do
    state = form(@writer)
    fields = Directory::SettingsForm::SECTIONS.fetch("limits").last
    path = admins_booking_settings_path(section: "limits")
    send_limits = ->(changes) do
      patch path, params: { booking_settings: state[:values].slice(*fields).merge(changes), setting_token: state[:tokens].slice(*fields) }
    end

    send_limits.call("payment_minutes" => "0", "reply_minutes" => "30")

    assert_response :unprocessable_content
    assert_single_card "履约时限"
    assert_select "#booking-settings-form[action=?]", path
    assert_select "#booking-settings-unsectioned, #booking_settings_patient_limit, #booking_settings_max_days", count: 0
    assert_select "#booking-settings-form[data-unsaved=true][data-error-field=?]", "booking_settings[payment_minutes]"
    assert_select "#booking_settings_payment_minutes.is-invalid[value='0']"
    assert_select "#booking_settings_reply_minutes[value='30']"
    assert_nil settings["reply_minutes"]

    send_limits.call("payment_minutes" => "25")
    assert_redirected_to path
    send_limits.call("payment_minutes" => "35")

    assert_response :unprocessable_content
    assert_single_card "履约时限"
    assert_select "[role=alert]", text: /已变化/
    assert_select "#booking_settings_payment_minutes[value='35']"
    assert_equal 25, settings["payment_minutes"]
  end

  test "an older full form lands on the page of its rejected field" do
    state = form(@writer)

    submit(state, "patient_limit" => "0")

    assert_response :unprocessable_content
    assert_single_card "档案行程"
    assert_select "#booking_settings_patient_limit.is-invalid[value='0']"
  end

  test "an older full form keeps every draft and signed version across cards until it is corrected" do
    state = form(@writer)
    drafts = { "max_days" => "7", "payment_minutes" => "25", "patient_limit" => "0" }

    submit(state, drafts)

    assert_response :unprocessable_content
    assert_single_card "档案行程"
    assert_select "#booking-settings-unsectioned"
    assert_select "#close-directory", count: 1
    page = rendered_state
    assert_equal state[:tokens], page[:tokens]
    assert_equal state[:values].merge(drafts), page[:values]
    assert_empty Log.where(category: "settings")

    submit(page, "patient_limit" => "12")

    assert_redirected_to admins_booking_settings_path
    assert_equal [ 7, 25, 12 ], settings.values_at("max_days", "payment_minutes", "patient_limit")
    assert_equal %w[directory.max_days directory.patient_limit directory.payment_minutes],
      Log.where(category: "settings").pluck(:action).sort
  end

  test "a stale older form keeps its old versions on retry and writes none of its drafts" do
    state = form(@writer)
    submit(form(@peer), "payment_minutes" => "20")
    assert_redirected_to admins_booking_settings_path
    sign_in @writer
    submit(state, "payment_minutes" => "30", "patient_limit" => "12")
    assert_response :unprocessable_content
    page = rendered_state
    assert_equal state[:tokens], page[:tokens]

    submit(page)

    assert_response :unprocessable_content
    assert_select "[role=alert]", text: /付款时限已变化/
    assert_equal state[:tokens], rendered_state[:tokens]
    assert_equal 20, settings["payment_minutes"]
    assert_not settings.key?("patient_limit")
  end

  test "a corrected older form cannot write after the grant is revoked" do
    state = form(@writer)
    submit(state, "payment_minutes" => "25", "patient_limit" => "0")
    assert_response :unprocessable_content
    page = rendered_state
    grant = Setting.find_by!(key: "admin_user_access:#{@writer.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => []))

    submit(page, "patient_limit" => "12")

    assert_response :forbidden
    assert_select "#booking-settings-form", count: 0
    assert_not settings.key?("payment_minutes")
    assert_not settings.key?("patient_limit")
  end

  test "a retried older form omits the settings it never signed" do
    state = form(@writer)
    absent = %w[reply_minutes material_minutes material_lead booking_leads]
    absent.each { |key| [ :values, :tokens ].each { |part| state[part].delete(key) } }
    submit(state, "patient_limit" => "0")
    assert_response :unprocessable_content
    page = rendered_state
    assert_equal state[:tokens], page[:tokens]
    assert_equal state[:values].keys.sort, page[:values].keys.sort

    submit(page, "patient_limit" => "12")

    assert_redirected_to admins_booking_settings_path
    assert_equal 12, settings["patient_limit"]
    assert_equal %w[directory.patient_limit], Log.where(category: "settings").pluck(:action)
  end

  test "unknown pages are not found" do
    state = form(@writer)

    get admins_booking_settings_path(section: "other")
    assert_response :not_found
    patch admins_booking_settings_path(section: "other"), params: { booking_settings: state[:values], setting_token: state[:tokens] }
    assert_response :not_found
  end

  test "L14 search only open places, stable IDs include both homonymous paths and the sixtieth result" do
    candidates = (1..60).map { |i| place(190_000+i, format("待检索地区%02d", i)) }
    state = form(@writer)
    get admins_booking_settings_path
    assert_select "#booking_settings_default_area_id option", count: 2
    get admins_booking_area_options_path(q: "西湖区")
    assert_response :ok
    assert_equal [ "#{@city.fullname} / 西湖区", "#{@other.fullname} / 西湖区" ], response.parsed_body.pluck("text")
    get admins_booking_area_options_path(q: "上城区")
    assert_response :ok
    assert_empty response.parsed_body
    get admins_booking_area_options_path(q: "待检索地区60")
    assert_response :ok
    assert_equal [ candidates.last.id.to_s ], response.parsed_body.pluck("value")

    submit(state, "default_area_id" => candidates.last.id.to_s)
    assert_redirected_to admins_booking_settings_path
    assert_equal candidates.last.id, settings["default_area_id"]
    state = form
    assert_equal candidates.last.id.to_s, state[:values]["default_area_id"]

    submit(state, "default_area_id" => "")
    assert_redirected_to admins_booking_settings_path
    assert_nil settings["default_area_id"]
    state = form
    candidates.first.update!(enabled: false)
    submit(state, "default_area_id" => candidates.first.id.to_s)
    assert_response :unprocessable_content
    assert_select "[role=alert]", text: /必须是已开放/
    assert_nil settings["default_area_id"]
    assert_equal 2, histories("default_area_id").size
  end

  test "one save writes both fields separately exactly once and both applications read the same result" do
    person = User.create!(platform: "wechat", nickname: "同一位验收用户")
    [ "verify_a", "verify_b" ].each do |key|
      app = App.create!(provider: "wechat", status: "active", appid: key)
      ua = UserApp.create!(app: app, user: person, openid: key)
      (@headers ||= {})[key] = { "Authorization" => "Bearer #{MiniProgramSession.issue!(ua).fetch(:token)}" }
    end
    choices = { "default_area_id" => @other.id.to_s, "hospital_enabled" => "0" }
    state = form(@writer)
    submit(state, choices)
    assert_response :unprocessable_content
    assert_select "[role=alert]", text: /请确认/
    assert_select "option[value=?][selected]", @other.id.to_s
    assert_select "#booking_settings_hospital_enabled_0[checked]", count: 1
    assert_equal [ @city.id, true ], settings.values_at("default_area_id", "hospital_enabled")
    assert_empty histories("default_area_id")
    assert_empty histories("hospital_enabled")

    submit(state, choices, confirm: "1")
    assert_redirected_to admins_booking_settings_path
    assert_equal [ @other.id, false, false, 0 ], settings.values_at("default_area_id", "hospital_enabled", "verify_mobile", "max_days")
    assert_equal [ true, nil ], [ @campus.reload.enabled?, @campus.deleted_at ]
    assert_equal [ [ @city.id, @other.id, 1 ] ], values("default_area_id")
    assert_equal [ [ true, false, 1 ] ], values("hospital_enabled")
    submit(state, choices, confirm: "1")
    assert_response :unprocessable_content
    assert_match /已变化/, response.body
    assert_equal 1, histories("hospital_enabled").size

    @headers.each do |key, header|
      get api_mini_program_areas_path(key), headers: header
      assert_response :ok
      assert_equal @other.id, response.parsed_body["current_area_id"]
      get api_mini_program_hospitals_path(key, area_id: @city.id), headers: header
      assert_response :ok
      assert_equal [ "closed", [] ], response.parsed_body.values_at("status", "items")
    end

    sign_in @peer
    %w[default_area_id hospital_enabled].each do |kind|
      filters = { operation: "directory.#{kind}", directory_target: Directory.booking.id }
      get admins_directory_history_path(kind)
      assert_redirected_to admins_operation_logs_path(filters)
      follow_redirect!
      assert_response :ok
      log = Directory::Change.history(kind, Directory.booking).sole
      assert_select "tbody tr", count: 1, text: /booking_writer/
      assert_select "tbody a[href=?]", admins_operation_log_path(log, filters)
    end
  end

  test "second history failure rolls both settings and the first history back with both drafts still visible" do
    state = form(@writer)
    real = Log.method(:record!)
    capture = []
    recorder = ->(**args) do
      capture << args[:action]
      raise ActiveRecord::RecordNotSaved if args[:action] == "directory.hospital_enabled"
      real.call(**args)
    end
    Log.define_singleton_method(:record!, &recorder)
    begin
      submit(state, { "default_area_id" => @other.id.to_s, "hospital_enabled" => "0" }, confirm: "1")
    ensure
      Log.define_singleton_method(:record!, real)
    end
    assert_response :unprocessable_content
    assert_equal %w[directory.default_area_id directory.hospital_enabled], capture
    assert_equal [ @city.id, true, false, 0 ], settings.values_at("default_area_id", "hospital_enabled", "verify_mobile", "max_days")
    assert_empty histories("default_area_id")
    assert_empty histories("hospital_enabled")
    assert_select "[role=alert]", text: /均保留原值/
    assert_select "#booking_settings_default_area_id option[value=?][selected]", @other.id.to_s
    assert_select "#booking_settings_hospital_enabled_1[checked]", count: 0
  end

  test "untouched fields from an older signed form cannot clobber another editor, ABA and removed grants are rejected" do
    writer = form(@writer)
    peer = form(@peer)
    submit(peer, { "hospital_enabled" => "0" }, confirm: "1")
    assert_redirected_to admins_booking_settings_path
    sign_in @writer
    submit(writer, "default_area_id" => @other.id.to_s)
    assert_redirected_to admins_booking_settings_path
    assert_equal [ @other.id, false ], settings.values_at("default_area_id", "hospital_enabled")

    fresh = form
    submit(fresh, "default_area_id" => @city.id.to_s)
    assert_response :see_other
    submit(writer, "default_area_id" => @nw.id.to_s)
    assert_response :unprocessable_content
    assert_match /默认地区已变化/, response.body
    assert_equal [ @city.id, false ], settings.values_at("default_area_id", "hospital_enabled")

    # A signed form cannot be submitted on behalf of another editor.
    submit(peer, "default_area_id" => @nw.id.to_s)
    assert_response :unprocessable_content
    assert_equal @city.id, settings["default_area_id"]

    active = form
    assert_no_difference("Log.where(action: 'directory.default_area_id').count") { submit(active) }
    assert_redirected_to admins_booking_settings_path
    grant = Setting.find_by!(key: "admin_user_access:#{@writer.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => []))
    submit(active, "default_area_id" => @nw.id.to_s)
    assert_response :forbidden
    assert_equal @city.id, settings["default_area_id"]
  end

  test "travel buffers are versioned independently and invalid submissions roll back" do
    original = form(@writer)
    assert_equal %w[10 30], original[:values].values_at("same_site_minutes", "other_site_minutes")
    submit(original, "same_site_minutes" => "12", "other_site_minutes" => "-1")
    assert_response :unprocessable_content
    assert_nil settings["same_site_minutes"]
    submit(original, "same_site_minutes" => "12", "other_site_minutes" => "25")
    assert_response :see_other
    assert_equal [ 12, 25 ], settings.values_at("same_site_minutes", "other_site_minutes")
    assert_equal [ [ 10, 12, 1 ] ], values("same_site_minutes")
    submit(original, "same_site_minutes" => "9")
    assert_response :unprocessable_content
    assert_equal 12, settings["same_site_minutes"]
  end

  test "payment deadline starts at fifteen minutes and has independent validation, versioning and access" do
    state = form(@writer)
    assert_equal "15", state[:values]["payment_minutes"]
    submit(state, "payment_minutes" => "0")
    assert_response :unprocessable_content
    assert_nil settings["payment_minutes"]
    submit(state, "payment_minutes" => "25")
    assert_redirected_to admins_booking_settings_path
    submit(state, "payment_minutes" => "14")
    assert_response :unprocessable_content
    assert_equal [ [ 15, 25, 1 ] ], values("payment_minutes")
    assert_nil settings["reply_minutes"]
    sign_in @desk
    get admins_booking_settings_path(section: "limits")
    assert_readonly "付款时限", "25 分钟"
    submit(state, "payment_minutes" => "9")
    assert_response :forbidden
    assert_equal 25, Directory.payment_minutes
  end

  test "family limit is positive, shared, versioned, audited and read only for desk" do
    state = form(@writer)
    assert_equal "10", state[:values]["patient_limit"]
    %w[0 -1 2.5 abc 2147483648].each do |bad|
      submit(state, "patient_limit" => bad)
      assert_response :unprocessable_content
      assert_not settings.key?("patient_limit")
    end
    submit(state, "patient_limit" => "12")
    assert_redirected_to admins_booking_settings_path
    submit(state, "patient_limit" => "11")
    assert_response :unprocessable_content
    assert_equal [ [ 10, 12, 1 ] ], values("patient_limit")
    sign_in @desk
    get admins_booking_settings_path(section: "records")
    assert_readonly "家庭档案上限", "每账号 12 份，含本人"
    submit(state, "patient_limit" => "9")
    assert_response :forbidden
    assert_equal 12, Directory.patient_limit
  end

  test "reply time has no invented default, is versioned separately and visible to the desk" do
    state = form(@writer)
    assert_empty state[:values]["reply_minutes"]
    submit(state, "reply_minutes" => "0")
    assert_response :unprocessable_content
    submit(state, "reply_minutes" => "45")
    assert_redirected_to admins_booking_settings_path
    submit(state, "reply_minutes" => "10")
    assert_response :unprocessable_content
    assert_equal 45, settings["reply_minutes"]
    assert_equal 1, histories("reply_minutes").count
    get admins_operation_log_path(histories("reply_minutes").first)
    assert_includes response.body, "45 分钟"
    sign_in @desk
    get admins_booking_settings_path(section: "limits")
    assert_readonly "协调答复时限", "45 分钟"
    submit(state, "reply_minutes" => "90")
    assert_response :forbidden
  end

  test "phone verification is an explicit switch with a safe operation log" do
    state = form(@writer)
    assert_equal "0", state[:values]["verify_mobile"]
    submit(state, "verify_mobile" => "1")
    assert_redirected_to admins_booking_settings_path
    assert_equal true, settings["verify_mobile"]
    get admins_operation_log_path(histories("verify_mobile").sole)
    assert_includes response.body, "开启"
    assert_includes response.body, "关闭"
    refute_includes response.body, "[FILTERED]"
  end

  private

  def booking_page(section)
    admins_booking_settings_path({ section: (section unless section == "conditions") }.compact)
  end

  def submitted_fields
    css_select("#booking-settings-form [name^='booking_settings[']").map { |input| input["name"][/\[(.+)\]/, 1] }.uniq
  end

  # One card, one level of tabs, and the active tab names the page.
  def assert_single_card(title)
    assert_select "#content .card", count: 1
    assert_select "#content .card > .card-header > h2.card-title", count: 1
    assert_select "#content [role=tablist], #content .collapse", count: 0
    assert_select "#content .nav-tabs", count: 1
    assert_select "#content .page-title", text: title
    assert_select "nav[aria-label=业务设置] a.active[aria-current=page]", count: 1, text: title
  end

  def assert_readonly(label, value)
    assert_select "#booking-settings-readonly input.form-control[disabled][aria-label=?][value=?]", label, value
  end

  def place(code, text, parent: nil, enabled: true)
    Area.create!(src: "booking-settings-fixture", src_id: code, name: text, fullname: text, parent: parent, enabled: enabled)
  end

  def form(actor = nil)
    sign_in actor if actor
    # Gather every page, as a form opened before the split still posts all of them.
    pages = Directory::SettingsForm::SECTIONS.keys.map do |section|
      get booking_page(section)
      assert_response :ok
      Nokogiri::HTML(response.body).at_css("#booking-settings-form").to_html
    end
    html = Nokogiri::HTML(pages.join)
    { tokens: Directory::Change::SETTING_KEYS.to_h { |k| [ k, html.at_css("input[name='setting_token[#{k}]']")["value"] ] },
      values: { "material_minutes" => html.at_css("#booking_settings_material_minutes")["value"].to_s,
                "material_lead" => html.at_css("#booking_settings_material_lead")["value"].to_s,
                "booking_leads" => html.at_css("#booking_settings_booking_leads")["value"].to_s,
                "complete_hours" => html.at_css("#booking_settings_complete_hours")["value"].to_s,
                "wait_minutes" => html.at_css("#booking_settings_wait_minutes")["value"].to_s,
                "accept_minutes" => html.at_css("#booking_settings_accept_minutes")["value"].to_s,
                "payment_minutes" => html.at_css("#booking_settings_payment_minutes")["value"].to_s,
                "verify_mobile" => html.at_css("#booking_settings_verify_mobile input[checked]")&.[]("value"),
                "reply_minutes" => html.at_css("#booking_settings_reply_minutes")["value"].to_s,
                "same_site_minutes" => html.at_css("#booking_settings_same_site_minutes")["value"],
                "other_site_minutes" => html.at_css("#booking_settings_other_site_minutes")["value"],
                "patient_limit" => html.at_css("#booking_settings_patient_limit")["value"],
                "max_days" => html.at_css("#booking_settings_max_days")["value"].to_s,
                "default_area_id" => html.at_css("#booking_settings_default_area_id option[selected]")&.[]("value").to_s,
                "hospital_enabled" => html.at_css("#booking_settings_hospital_enabled_1[checked]") ? "1" : "0" } }
  end

  # What a browser would send back from a rejected older form.
  def rendered_state
    assert_select "#booking-settings-form[action=?]", admins_booking_settings_path
    html = css_select("#booking-settings-form").sole
    tokens = html.css("input[name^='setting_token[']").to_h { |input| [ input["name"][/\[(.+)\]/, 1], input["value"] ] }
    values = {}
    html.css("[name^='booking_settings[']").each do |field|
      key = field["name"][/\[(.+)\]/, 1]
      if field.name == "select"
        values[key] = field.at_css("option[selected]")&.[]("value").to_s
      elsif !field["type"].in?(%w[radio checkbox]) || field["checked"]
        values[key] = field["value"].to_s
      end
    end
    { tokens: tokens, values: values }
  end

  def submit(state, values = nil, confirm: "0", **additional)
    patch admins_booking_settings_path, params: { booking_settings: state.fetch(:values).merge(values || additional),
      setting_token: state.fetch(:tokens), confirm_close: confirm }
  end

  def histories(kind) = Directory::Change.history(kind, @config).order(:id)
  def values(kind) = histories(kind).map { |log| [ log.details["before"][kind], log.details["after"][kind], log.details["version"] ] }
  def settings = @config.reload.settings
end
