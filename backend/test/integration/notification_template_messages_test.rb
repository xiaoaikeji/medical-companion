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

  test "template editor saves shared switches without rebinding, inviting or sending" do
    get admins_template_messages_path(app_id: @b.id)
    assert_response :ok
    path = css_select("#notice-settings form").sole["action"]
    fields = %w[notice_accepted notice_important_accepted notice_retry_minutes]
    tokens = fields.to_h { |key| [ key, css_select("#notice-settings input[name='buyer_token[#{key}]']").sole["value"] ] }
    options = { notice_accepted: "1", notice_important_accepted: "important", notice_retry_minutes: "4,2" }
    assert_no_difference([ "Notification.count", "Setting.where(key: 'notification').count" ]) do
      patch path, params: { buyer_rule: options, buyer_token: tokens }
      assert_redirected_to admins_template_messages_path(app_id: @b.id)
    end
    assert_equal 1, @reads
    assert_equal 3, Log.directory_changes.count
    [ @a, @b ].each do |account|
      get admins_template_messages_path(app_id: account.id)
      assert_select "tr[data-template-event='appointment.accepted']" do
        assert_select "td", text: "已开启"
        assert_select "td", text: "重要"
        assert_select ".badge", text: "未绑定"
      end
      assert_select "#notice-settings #buyer_rule_notice_retry_minutes[value='4，2']"
    end
    switch = "notice_accepted"
    fresh = css_select("#notice-settings input[name='buyer_token[#{switch}]']").sole["value"]
    patch path, params: { buyer_rule: options, buyer_token: tokens }
    assert_response :unprocessable_content
    assert_select "a[href=?]", admins_template_messages_path(app_id: @b.id), text: /返回微信模板绑定/
    assert_equal 3, Log.directory_changes.count
    patch path, params: { buyer_rule: { switch => "0" }, buyer_token: { switch => fresh } }
    assert_redirected_to admins_template_messages_path(app_id: @b.id)
    assert_equal true, Directory::BuyerNoticeRules.importance("appointment.accepted")["important"]
    assert_equal false, Setting.find_by!(key: "notifications").settings.dig("events", "appointment.accepted", "enabled")
    assert_empty @sent
  end

  test "business roles have the shared rule only and cannot open an account, binding or template return" do
    get admins_template_messages_path(app_id: @a.id)
    path = css_select("#notice-settings form").sole["action"]
    token = css_select("#notice-settings input[name='buyer_token[notice_accepted]']").sole["value"]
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

  test "no account still allows the global reminder form without exposing a binding action" do
    App.where(id: [ @a.id, @b.id ]).update_all(app_type: "mini_program")
    get admins_template_messages_path
    assert_response :ok
    assert_select "#notice-settings [role=radiogroup]", count: 8
    assert_select "#template-binding, [data-template-edit]", count: 0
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
    assert_select "tr[data-explicit-fields=true]", count: 8
    assert_select "#template-binding [data-template-choice]", count: 1
    assert_select "#template-binding [data-template-preview]", count: 1
    assert_select "#template-binding .modal-dialog-scrollable [data-template-guide]"
    assert_select "a[href=?]", admins_booking_settings_path(anchor: "buyer-notices"), count: 0
    assert_equal [ "提醒设置", "回复内容" ], css_select(".page-header button, .page-header a").map { |a| a.text.strip }
    assert_select ".page-header a.btn-sm[href=?] svg", admins_reply_contents_path(app_id: @a.id)
    assert_select ".page-header button.btn-sm[data-bs-target='#notice-settings'] svg"
    assert_select "#notice-settings .modal-dialog-scrollable", /适用于所有公众号/
    assert_select "#notice-settings form[action=?]", admins_buyer_notices_path(from_templates: 1, app_id: @a.id)
    assert_select "#notice-settings [role=radiogroup]", count: 8
    assert_select "[data-template-event='appointment.accepted']" do
      assert_select "td[data-template-title]", text: "活动开始提醒"
      assert_select "td .badge", text: "已绑定"
      assert_select "td", text: "已关闭"
      assert_select "button[data-template-edit]", /修改/
      assert_select "button[data-template-unbind]:not(.d-none)"
    end
    assert_select "[data-template-event='appointment.material_needed']" do
      assert_select "td .badge", text: "未绑定"
      assert_select "td", text: "已开启"
      assert_select "button[data-template-edit]", /绑定/
      assert_select "button[data-template-unbind]:not(.d-none)", count: 0
    end
    assert_select "[data-template-event='activity_start']", text: /已开启|已关闭/, count: 0
    get admins_template_messages_path(app_id: @b.id)
    assert_select "[data-template-event='appointment.accepted'] .badge", text: "未绑定"
    assert_empty @sent
  end

  test "the account header retains the reminder shortcut even without available templates" do
    @template_error = true
    get admins_template_messages_path(app_id: @b.id)
    assert_response :success
    assert_select "[data-template-editor]", count: 0
    assert_select ".page-header button[data-bs-target='#notice-settings']", count: 1
    assert_select "[data-explicit-fields=true]", count: 8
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
    assert_select "[data-template-event='activity_start'] .badge", text: "待核对"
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
