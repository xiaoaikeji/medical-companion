require "test_helper"
require "sidekiq/testing"
require_relative "../support/wechat_http_test"

class NotificationTemplateMessagesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include WechatHttpTest

  setup do
    install_wechat_stubs
    @admin = create_authorized_admin!(username: "template_admin")
    sign_in @admin
    @a, @b = %w[wxTemplateA wxTemplateB].map do |appid|
      App.create!(provider: "wechat", app_type: "official_account", appid: appid).tap do |account|
        configure_account(account)
      end
    end
    @recipient = UserApp.create!(app: @a, user: User.create!(platform: "wechat"), openid: "fan-a")
    @recipient.create_official_account_fan!(subscribed: true, observed_at: Time.current)
    @config = Notifications::AccountConfiguration.new(@a)
    @reads = 0
    @sent = []
    @stubs.get("/cgi-bin/template/get_all_private_template") do |env|
      @reads += 1
      if @template_error
        response_for(errcode: 48001)
      else
        response_for(template_list: [ { template_id: "tpl-#{env.params['access_token']}", title: "活动开始提醒", content: "活动名称：{{thing1.DATA}}\n开始时间：{{time2.DATA}}" } ])
      end
    end
    @stubs.post("/cgi-bin/message/template/send") do |env|
      @sent << [ env.params["access_token"], JSON.parse(env.body) ]
      response_for(errcode: 0, msgid: @sent.size)
    end
  end
  teardown { remove_wechat_stubs }

  test "one click saves one current field, shared across accounts, without publishing other rules" do
    get admins_template_messages_path(app_id: @b.id)
    assert_response :ok
    path = css_select("[data-notice-url]").sole["data-notice-url"]
    token = ->(kind) { css_select("[data-notice-field='#{kind}']").sole["data-notice-token"] }
    switch = "notice_accepted"
    importance = "notice_important_accepted"
    first, priority = token.call(switch), token.call(importance)
    retry_token = css_select("#notice-settings input[name='buyer_token[notice_retry_minutes]']").sole["value"]
    assert_select "tr[data-template-event='appointment.accepted'] td .badge.bg-secondary-lt[data-importance-state]", text: "普通", count: 2
    assert_select "button[data-notice-field='#{importance}'][value=important]", text: /设为重要/
    save = ->(kind, signature, value) do
      patch path, params: { field: kind, buyer_rule: { kind => value }, buyer_token: { kind => signature } }, as: :json
    end
    assert_no_difference([ "Notification.count", "Setting.where(key: 'notification').count" ]) do
      save.call(switch, first, "1")
      assert_response :ok
      fresh = response.parsed_body.fetch("token")
      refute_equal first, fresh
      assert_nil Directory::BuyerNoticeRules.importance("appointment.accepted")
      refute Setting.find_by!(key: "notifications").settings.key?("buyer_importance")
      save.call(switch, first, "1")
      assert_response :unprocessable_content
      assert_equal "1", response.parsed_body["value"]
      save.call(importance, priority, "important")
      assert_response :ok
      save.call(switch, fresh, "0")
      assert_response :ok
      assert_equal "0", response.parsed_body["value"]
      assert_equal true, Directory::BuyerNoticeRules.importance("appointment.accepted")["important"]
      patch path, params: { buyer_rule: { notice_retry_minutes: "4,2" }, buyer_token: { notice_retry_minutes: retry_token } }
      assert_redirected_to admins_template_messages_path(app_id: @b.id)
    end
    assert_equal 1, @reads
    assert_equal 4, Log.directory_changes.count
    [ @a, @b ].each do |account|
      get admins_template_messages_path(app_id: account.id)
      assert_select "tr[data-template-event='appointment.accepted']" do
        assert_select "td .badge.bg-secondary-lt[data-notice-state]", text: "已关闭", count: 2
        assert_select "td .badge.bg-orange-lt[data-importance-state]", text: "重要", count: 2
        assert_select "[data-template-status]", text: "未绑定"
      end
      assert_select "#notice-settings #buyer_rule_notice_retry_minutes[value='4，2']"
    end
    save.call(importance, token.call(importance), "ordinary")
    assert_response :ok
    assert_equal false, Directory::BuyerNoticeRules.importance("appointment.accepted")["important"]
    assert_empty @sent
  end

  test "retry dialog stays on the selected template account after a failed edit and only saves its own rule" do
    get admins_template_messages_path(app_id: @b.id)
    path = css_select("#notice-settings form").sole["action"]
    token = css_select("#notice-settings input[name='buyer_token[notice_retry_minutes]']").sole["value"]
    save = ->(value) do
      patch path, xhr: true, params: { buyer_rule: { notice_retry_minutes: value }, buyer_token: { notice_retry_minutes: token } }
    end
    assert_no_difference [ "Notification.count", "Log.directory_changes.count" ] do
      save.call("5，0")
      assert_response :unprocessable_content
      assert_equal "application/json", response.media_type
      assert response.parsed_body.fetch("invalid")
      assert_match(/间隔的分钟数/, response.parsed_body.fetch("error"))
      assert_not response.parsed_body.key?("redirect")
    end

    assert_difference "Log.directory_changes.count", 1 do
      save.call("5，15")
      assert_response :success
      assert_equal admins_template_messages_path(app_id: @b.id), response.parsed_body.fetch("redirect")
      save.call("30")
      assert_response :unprocessable_content
      assert_not response.parsed_body.fetch("invalid")
      assert_equal [ 5, 15 ], Setting.find_by!(key: "notifications").settings["retry_minutes"]
      sign_in create_authorized_admin!(username: "retry_operator", role: "operator")
      save.call("1")
      assert_response :forbidden
    end
    assert_equal 1, @reads
    assert_empty @sent
  end

  test "stale tabs, borrowed tokens, mixed payloads and lost access cannot overwrite a row" do
    path = admins_buyer_notices_path(from_templates: 1, app_id: @a.id)
    key = "notice_accepted"
    get path, params: { field: key }, as: :json
    token = response.parsed_body.fetch("token")
    other = create_authorized_admin!(username: "other_editor")
    sign_in other
    body = { field: key, buyer_rule: { key => "1" }, buyer_token: { key => token } }
    patch path, params: body, as: :json
    assert_response :unprocessable_content
    patch path, params: body.merge(buyer_token: { key => response.parsed_body.fetch("token") }), as: :json
    assert_response :success
    sign_in @admin
    patch path, params: body, as: :json
    assert_response :unprocessable_content
    assert_equal "1", response.parsed_body["value"]
    fresh = response.parsed_body.fetch("token")
    patch path, params: { field: key, buyer_rule: { key => "0", notice_submitted: "1" }, buyer_token: { key => fresh } }, as: :json
    assert_response :unprocessable_content
    Setting.find_by!(key: "admin_user_access:#{@admin.id}").update!(settings: {})
    patch path, params: { field: key, buyer_rule: { key => "0" }, buyer_token: { key => fresh } }, as: :json
    assert_response :forbidden
    get path, params: { field: key }, as: :json
    assert_response :forbidden
    assert_equal 1, Log.directory_changes.count
    assert_empty @sent
  end

  test "an unreadable original is blocked and a legacy unconfirmed importance remains explicit" do
    Setting.create!(key: "notifications", settings: { buyer_importance: {
      "appointment.accepted" => true, "appointment.submitted" => "true"
    } })
    get admins_template_messages_path(app_id: @a.id)
    assert_select "tr[data-template-event='appointment.accepted'] td .badge.bg-warning-lt[data-importance-state]", text: "原值未发布", count: 2
    assert_select "tr[data-template-event='appointment.submitted'] td .badge.bg-warning-lt[data-importance-state]", text: "原值待核实", count: 2
    assert_select "button[data-notice-field=notice_important_submitted]", count: 0
    assert_empty Log.directory_changes
  end

  test "JSON bind and unbind receipts contain only the revision written by that edit" do
    @a.update!(verified_digest: AppConfiguration.new(@a).digest(@a.appsecret))
    path = admins_app_template_message_path(@a)
    body = { event: "appointment.accepted", template_id: "tpl-#{@a.appid}", revision: @config.revision,
      mapping: { thing1: "tip", time2: "occurred_at" } }
    patch path, params: { template_binding: body }, as: :json
    assert_response :success
    token = response.parsed_body.fetch("revision")
    assert_equal @config.revision, token
    assert_nil Directory::BuyerNoticeRules.importance("appointment.accepted")
    assert_empty Log.directory_changes
    delete path, params: { template_binding: body.slice(:event, :revision) }, as: :json
    assert_response :unprocessable_content
    delete path, params: { template_binding: body.slice(:event).merge(revision: token) }, as: :json
    assert_response :success
    assert_equal @config.revision, response.parsed_body["revision"]
    assert_nil @config.data.dig("template_bindings", body[:event])
    assert_empty Log.directory_changes
    assert_empty @sent
  end

  test "business roles have the shared rule only and cannot open an account, binding or template return" do
    get admins_template_messages_path(app_id: @a.id)
    path = css_select("#notice-settings form").sole["action"]
    token = css_select("[data-notice-field=notice_accepted]").sole["data-notice-token"]
    reads = @reads
    %w[operator customer_service].each do |role|
      actor = create_authorized_admin!(username: "restricted_#{role}", role: role)
      sign_in actor
      get admins_booking_settings_path
      assert_select "a[href=?]", admins_buyer_notices_path, text: /订单提醒/
      assert_select "#buyer-notices", count: 0
      get admins_buyer_notices_path
      assert_response :success
      assert_select "#buyer-notices-form", count: role == "operator" ? 1 : 0
      assert_select "[data-template-editor], [data-template-choice], [data-template-event]", count: 0
      refute_includes response.body, @a.appid
      refute_includes response.body, "活动开始提醒"
      assert_select "a[href*='template_messages']", count: 0
      get admins_template_messages_path(app_id: @a.id)
      assert_response :forbidden
      get admins_buyer_notices_path(app_id: @a.id)
      assert_response :forbidden
      patch path, params: { buyer_rule: { notice_accepted: "1" }, buyer_token: { notice_accepted: token } }
      assert_response :forbidden
      patch admins_app_template_message_path(@a), params: { template_binding: { event: "appointment.accepted" } }
      assert_response :forbidden
      delete admins_app_template_message_path(@a), params: { template_binding: { event: "appointment.accepted" } }
      assert_response :forbidden
    end
    sign_in @admin
    Setting.find_by!(key: "admin_user_access:#{@admin.id}").update!(settings: {})
    patch path, params: { buyer_rule: { notice_accepted: "1" }, buyer_token: { notice_accepted: token } }
    assert_response :forbidden
    assert_equal reads, @reads
    assert_empty Log.directory_changes
    assert_empty @sent
  end

  test "only a nondefault account adds a reset beside retry settings in the template header" do
    [ admins_template_messages_path, admins_template_messages_path(app_id: @a.id) ].each do |path|
      get path
      assert_response :success
      assert_select "main a", text: "重置筛选", count: 0
      assert_select ".page-header button[data-bs-target='#notice-settings']", count: 1
    end

    get admins_template_messages_path(app_id: @b.id)
    assert_response :success
    assert_equal %w[重置筛选 重试设置 回复内容], css_select(".page-header .btn").map { |action| action.text.strip }
    assert_select "main a", text: "重置筛选", count: 1
    assert_select ".page-header .btn-sm", count: 0
    assert_select ".page-header .flex-nowrap > .btn", count: 3
    assert_select ".page-header a.btn[href=?]", admins_template_messages_path, text: "重置筛选"
    assert_select ".page-header a[href=?]", admins_reply_contents_path(app_id: @b.id)
    assert_select "#notice-settings form[action=?]", admins_buyer_notices_path(from_templates: 1, app_id: @b.id)
  end

  test "no account still allows the global reminder form without exposing a binding action" do
    App.where(id: [ @a.id, @b.id ]).update_all(app_type: "mini_program")
    get admins_template_messages_path
    assert_response :ok
    assert_select "[data-notice-field]", count: 2 * Appointments::BuyerNotice::LABELS.size
    assert_select "#notice-settings [data-notice-field], #notice-settings select", count: 0
    assert_select "#template-binding, [data-template-edit]", count: 0
    assert_select "main a", text: "重置筛选", count: 0
    assert_includes response.body, "还没有公众号"
    assert_equal 0, @reads
  end

  test "each reminder shows binding and switch separately with one shared editor" do
    @a.update!(verified_digest: AppConfiguration.new(@a).digest(@a.appsecret))
    Setting.create!(key: "notifications", settings: { events: { "appointment.material_needed" => { enabled: true } } })
    patch admins_app_template_message_path(@a), as: :json, params: { template_binding: {
      event: "appointment.accepted", template_id: "tpl-#{@a.appid}", revision: @config.revision,
      mapping: { thing1: "tip", time2: "occurred_at" }
    } }
    assert_response :success
    get admins_template_messages_path(app_id: @a.id)
    assert_response :success
    assert_select "tr[data-explicit-fields=true]", count: Appointments::BuyerNotice::LABELS.size
    row = css_select("tr[data-template-event='appointment.accepted']").sole
    assert_equal %w[提醒事项 微信模板 本号绑定 提醒 重要性 操作], row.ancestors("table").first.css("th").map(&:text)
    assert_equal %w[修改 开启 设为重要 解除], row.css("td:last-child button").map { |button| button.text.strip }
    assert_equal 4, row.css("td:last-child button.btn-sm svg").size
    assert_empty row.css("td:not(:last-child) [data-notice-field]")
    assert_select "[data-notice-url] [data-template-feedback][aria-live=polite]", count: 1
    assert_includes response.body, 'data-feedback-icon="success"'
    assert_includes response.body, 'data-feedback-icon="danger"'
    assert_select "#template-binding [data-template-choice]", count: 1
    assert_select "#template-binding [data-template-preview]", count: 1
    assert_select "#template-binding .modal-dialog-scrollable [data-template-guide]"
    assert_select "a[href=?]", admins_booking_settings_path(anchor: "buyer-notices"), count: 0
    assert_equal [ "重试设置", "回复内容" ], css_select(".page-header button, .page-header a").map { |a| a.text.strip }
    assert_select ".page-header .btn-sm", count: 0
    assert_select ".page-header a.btn[href=?] svg", admins_reply_contents_path(app_id: @a.id)
    assert_select ".page-header button.btn[data-bs-target='#notice-settings'] svg"
    assert_select "#notice-settings .modal-dialog-scrollable", /重试间隔/
    assert_select "#notice-settings form[action=?]", admins_buyer_notices_path(from_templates: 1, app_id: @a.id)
    assert_select "[data-notice-field]", count: 2 * Appointments::BuyerNotice::LABELS.size
    assert_select "#notice-settings [data-notice-field], #notice-settings select", count: 0
    assert_select "[data-template-event='appointment.accepted']" do
      assert_select "td[data-template-title]", text: "活动开始提醒"
      assert_select "td [data-template-status]", text: "已绑定"
      assert_select "td .badge.bg-secondary-lt[data-notice-state]", text: "已关闭", count: 2
      assert_select "button[data-template-edit]", /修改/
      assert_select "button[data-template-unbind]:not(.d-none)"
    end
    assert_select "[data-template-event='appointment.material_needed']" do
      assert_select "td [data-template-status]", text: "未绑定"
      assert_select "td .badge.bg-success-lt[data-notice-state]", text: "已开启", count: 2
      assert_select "button[data-template-edit]", /绑定/
      assert_select "button[data-template-unbind]:not(.d-none)", count: 0
    end
    assert_select "[data-template-event='activity_start']", text: /已开启|已关闭/, count: 0
    get admins_template_messages_path(app_id: @b.id)
    assert_select "[data-template-event='appointment.accepted'] [data-template-status]", text: "未绑定"
    assert_empty @sent
  end

  test "the account header retains the reminder shortcut even without available templates" do
    @template_error = true
    get admins_template_messages_path(app_id: @b.id)
    assert_response :success
    assert_select "[data-template-editor]", count: 0
    assert_select ".page-header button[data-bs-target='#notice-settings']", count: 1
    assert_select "[data-explicit-fields=true]", count: Appointments::BuyerNotice::LABELS.size
    assert_select "[data-template-edit]", count: 0
    assert_select ".page-header a[href=?]", admins_reply_contents_path(app_id: @b.id)
    assert_empty @sent
  end

  test "即使微信模板不可读，解除当前事件也保留其他事件和账号的绑定" do
    Notifications::EventCatalog.register("activity_reminder", label: "另一活动", fields: {
      "activity_name" => { label: "活动名称", type: "text" }, "starts_at" => { label: "开始时间", type: "time" }
    })
    [ @a, @b ].each do |app|
      config = Notifications::AccountConfiguration.new(app)
      %w[activity_start activity_reminder].each do |event|
        patch admins_app_template_message_path(app), params: { template_binding: { event: event,
          template_id: "tpl-#{app.appid}", revision: config.revision, mapping: { thing1: "activity_name", time2: "starts_at" } } }, as: :json
        assert_response :success
      end
    end
    @template_error = true
    get admins_template_messages_path(app_id: @a.id)
    assert_response :success
    assert_equal %w[activity_reminder activity_start], css_select("[data-template-event][data-explicit-fields=false]").map { |el| el["data-template-event"] }.sort
    assert_select "[data-template-event='activity_start'] [data-template-unbind]:not(.d-none)"
    assert_select "[data-template-event='activity_start'] [data-template-choice]", count: 0
    assert_select "#template-binding, [data-template-edit]", count: 0
    assert_select "[data-template-event='activity_start'] [data-template-status]", text: "待核对"
    revision = css_select("#unbind-template-activity_start input[name='template_binding[revision]']").sole["value"]
    delete admins_app_template_message_path(@a), params: { template_binding: { event: "activity_start", revision: revision } }
    assert_redirected_to admins_template_messages_path(app_id: @a.id)
    assert_equal [ "activity_reminder" ], @config.data.fetch("template_bindings").keys
    assert_includes Notifications::AccountConfiguration.new(@b).data.fetch("template_bindings"), "activity_start"
    assert Log.exists?(action: "notification.template_unbind", target_id: @a.id, status: "success")
  ensure
    Notifications::EventCatalog.definitions.delete("activity_reminder")
  end

  test "读出微信字段并建议配置一次，两次活动复用相同绑定和真实数据" do
    get admins_template_messages_path(app_id: @a.id)
    assert_response :success
    assert_includes response.body, "活动开始提醒"
    assert_equal({ "thing1" => "活动名称", "time2" => "开始时间" }, Notifications::TemplateMessages.fields("活动名称：{{thing1.DATA}}\n开始时间：{{time2.DATA}}"))
    assert_equal "activity_name", Notifications::TemplateMessages.guess("activity_start", "thing1", "活动名称")
    assert_equal "starts_at", Notifications::TemplateMessages.guess("activity_start", "time2", "开始时间")
    patch admins_app_template_message_path(@a), params: { template_binding: { event: "activity_start", template_id: "tpl-wxTemplateA", revision: @config.revision, mapping: { thing1: "activity_name", time2: "starts_at" } } }, as: :json
    assert_response :success
    reads = @reads
    service = Notifications::TemplateMessages.new(@a)
    2.times do |index|
      task = service.deliver(event: "activity_start", subject: @a, recipients: [ @recipient ],
        data: { activity_name: "第#{index + 1}场活动", starts_at: Time.zone.local(2026, 11, 28 + index, 14) },
        idempotency_key: "activity:#{index}", jump: { url: "https://example.com/activities/#{index}" }).sole
      2.times { Notifications::Delivery.run(task.id) }
      assert_equal "sent", task.reload.status
    end
    assert_equal reads, @reads
    assert_equal [ "第1场活动", "第2场活动" ], @sent.map { |_, body| body.dig("data", "thing1", "value") }
    assert_equal [ "2026年11月28日 14:00", "2026年11月29日 14:00" ], @sent.map { |_, body| body.dig("data", "time2", "value") }
    assert_equal [ "wxTemplateA" ], @sent.map(&:first).uniq
    assert_equal 1, Log.where(action: "notification.template_bind", status: "success").count
    assert_empty Notifications::AccountConfiguration.new(@b).data
  end

  test "同机构 B 模板、粉丝身份不能用于 A；计划发送由业务提供" do
    service = Notifications::TemplateMessages.new(@a)
    assert_raises(Notifications::Error) { service.bind!(event: "activity_start", template_id: "tpl-wxTemplateB", mapping: {}, revision: @config.revision, actor: @admin) }
    service.bind!(event: "activity_start", template_id: "tpl-wxTemplateA", mapping: { thing1: "activity_name", time2: "starts_at" }, revision: @config.revision, actor: @admin)
    other = UserApp.create!(app: @b, user: User.create!(platform: "wechat"), openid: "fan-b")
    other.create_official_account_fan!(subscribed: true, observed_at: Time.current)
    input = { event: "activity_start", subject: @a, data: { activity_name: "周末活动", starts_at: Time.current }, idempotency_key: "next", scheduled_at: 1.hour.from_now }
    assert_raises(ActiveRecord::RecordNotFound) { service.deliver(**input, recipients: [ other ]) }
    row = service.deliver(**input, recipients: [ @recipient ]).sole
    Notifications::Delivery.run(row.id)
    assert_empty @sent
    sign_in Admin.create!(username: "template_support", role: "customer_service")
    get admins_template_messages_path(app_id: @a.id)
    assert_response :forbidden
    patch admins_app_template_message_path(@a), params: { template_binding: {} }
    assert_response :forbidden
  end
end
