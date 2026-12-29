require "test_helper"
require "sidekiq/testing"
require_relative "../support/mini_program_staff_orders"
require_relative "../support/wechat_http_test"

class MiniProgramAppointmentNoticeChannelTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders
  include WechatHttpTest

  EVENT = "appointment.accepted"
  NOTICE = Appointments::InvitationNotice
  DELIVERY = Notifications::DeliveryWorker
  MAPPING = { thing1: "tip", time2: "occurred_at", phrase3: "status" }.freeze

  setup do
    install_wechat_stubs
    prepare_staff
    @admin = create_authorized_admin!(username: "appointment_sender")
    @official = App.create!(provider: "wechat", app_type: "official_account", appid: "wxOrderService", nickname: "接单进度")
    sources = [ *@apps, @official ]
    confirm_platform!(*sources, operator: @admin)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ sources.map(&:appid) ] })
    sources.each do |app|
      configure_account(app)
      app.update!(verified_digest: AppConfiguration.new(app).digest(app.appsecret))
    end
    @buyer.user_apps.update_all(unionid: "buyer-union")
    @fan = UserApp.create!(app: @official, user: @buyer, openid: "buyer-channel", unionid: "buyer-union")
    @fan.create_official_account_fan!(subscribed: true, observed_at: Time.current)
    @sent = []
    @other_channel = []
    @template = { template_id: "appointment-progress", title: "订单进度", content: "提示：{{thing1.DATA}}\n时间：{{time2.DATA}}\n状态：{{phrase3.DATA}}" }
    @stubs.get("/cgi-bin/template/get_all_private_template") { response_for(template_list: @templates || [ @template ]) }
    @stubs.get("/cgi-bin/user/info") do |env|
      @during_lookup&.call
      response_for(openid: env.params["openid"], subscribe: 1, unionid: @fan.unionid)
    end
    @stubs.post("/cgi-bin/message/template/send") do |env|
      @sent << [ env.params["access_token"], JSON.parse(env.body) ]
      @receipt || response_for(errcode: 0, msgid: @sent.size)
    end
    %w[/cgi-bin/message/custom/send /cgi-bin/webhook/send].each do |path|
      @stubs.post(path) do |env|
        @other_channel << env.url.path
        @receipt || response_for(errcode: 0)
      end
    end
    @events = Setting.create!(key: "notifications", settings: { events: { EVENT => { enabled: true } } })
    source = @apps.first
    source.with_lock { Appointments::NoticeAccount.new(source).change!(@official.id.to_s, @admin) }
    Notifications::TemplateMessages.new(@official).bind!(event: EVENT, template_id: @template[:template_id],
      mapping: MAPPING, revision: Notifications::AccountConfiguration.new(@official).revision, actor: @admin)
  end

  teardown { remove_wechat_stubs }

  test "the real staff API enqueues after commit and reaches only the original buyer at the chosen official account" do
    staff_booking
    original = version
    before = AppointmentNoticeWorker.jobs.size
    Order.transaction(requires_new: true) do
      accept_staff_order
      assert_equal before, AppointmentNoticeWorker.jobs.size
      raise ActiveRecord::Rollback
    end
    assert_equal before, AppointmentNoticeWorker.jobs.size
    refute Log.exists?(action: EVENT)
    accept_staff_order
    log = Log.where(action: EVENT).sole
    assert_equal [ [ log.id ] ], AppointmentNoticeWorker.jobs.drop(before).pluck("args")
    staff_request("#{invitation}/response", { version: original, decision: "accept" }, status: :not_found)
    assert_equal 1, Log.where(action: EVENT).count
    jobs = DELIVERY.jobs.size
    2.times { AppointmentNoticeWorker.new.perform(log.id) }
    row = Notification.where(subject: @row, event: EVENT).sole
    assert_equal [ [ row.id ] ], DELIVERY.jobs.drop(jobs).pluck("args")
    assert_equal @apps.first.id, @row.app_id
    assert_not_equal @program.id, @row.app_id
    assert_equal @official.id, row.payload.dig("target", "app_id")
    assert_equal @fan.id, row.payload.dig("target", "user_app_id")
    deliver(row)
    assert_equal "sent", row.status
    assert_equal 1, row.attempt_count
    token, body = @sent.sole
    assert_equal @official.appid, token
    assert_equal @fan.openid, body.fetch("touser")
    assert_equal @template[:template_id], body["template_id"]
    assert_equal "已接单", body.dig("data", "phrase3", "value")
    assert_equal %w[client_msg_id data template_id touser], body.keys.sort
    [ @worker.nickname, @binding.openid, @row.order_no, @patient.name, @patient.phone, @patient.id_number,
      @hospital.name, @taker.name, @taker.phone ].each { |value| refute_includes [ row.payload, body ].to_json, value }
    assert_empty @other_channel
  end

  test "a plain message or a different channel cannot stand in for a verified buyer template" do
    row = queued
    targets = [ row.payload.fetch("target").except("order_notice"), Notifications::Channels::WecomGroup.target("mock-notice-group") ]
    targets.each do |target|
      copy = Notifications.dispatch(event: EVENT, subject: @row, target: target,
        messages: [ { id: "other", type: "text", content: { text: "测试" } } ], idempotency_key: "different")
      deliver(copy)
      assert_predicate copy, :disabled?
      assert_empty copy.retryable_ids
    end
    assert_empty @sent
    assert_empty @other_channel
    deliver(row)
    assert_equal 1, @sent.size
  end

  test "a partially retained template mapping does not create an incomplete notification" do
    setting = Setting.find_by!(key: "notification")
    data = setting.settings.deep_dup
    data.dig("accounts", @official.appid, "template_bindings", EVENT, "mapping").delete("thing1")
    setting.update!(settings: data)
    staff_booking
    accept_staff_order
    log = Log.where(action: EVENT).sole
    2.times { assert_equal :pending, AppointmentNoticeWorker.new.perform(log.id) }
    assert_empty Notification.where(event: EVENT)
    assert_equal 1, Log.where(action: "notification.order_skipped", target_id: @row.id).count
    assert_empty @sent
  end

  test "a duplicated remote template identifier cannot select a replacement by list position" do
    row = queued
    @templates = [ @template, @template.merge(title: "另一个用途") ]
    deliver(row)
    assert_predicate row, :disabled?
    assert_empty @sent
  end

  test "a binding or account revoked during the remote check is rechecked before delivery" do
    row = queued
    @during_lookup = -> { @fan.update!(status: "disabled") }
    deliver(row)
    assert_predicate row, :disabled?
    assert_empty @sent
    assert_empty @other_channel
  end

  test "a malformed positive-looking receipt remains uncertain after repeated delivery and manual retry" do
    row = queued
    @receipt = response_for(errcode: "0x0", errmsg: "not for logs")
    deliver(row)
    assert_predicate row, :uncertain?
    assert_equal "awaiting_verification", row.results.sole["stage"]
    assert_equal 1, @sent.size
    assert_empty row.retryable_ids
    assert_raises(Notifications::Error) { Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin) }
    refute_includes row.reload.response_data.to_json, "not for logs"
  end

  test "contradictory channel results cannot become a successful send or a replayable failure" do
    row = queued
    @receipt = [ 200, { "Content-Type" => "application/json" }, '{"errcode":0,"errcode":40014}' ]
    deliver(row)
    assert_predicate row, :uncertain?
    assert_empty row.retryable_ids
    assert_equal 1, @sent.size
    assert_raises(HttpConnection::Unavailable) { Wecom::WebhookClient.new.send_message("mock-group", "测试") }
  end

  test "old disabled reminder options do not suppress the original invitation or the overdue handoff" do
    @events.update!(settings: { events: { NOTICE::REMINDER => false, Appointments::Materials::REMINDER => false } })
    @settings.update!(settings: @settings.settings.merge("material_minutes" => 60))
    @service.update!(rules: @service.rules.merge("required_documents" => [ 1 ]))
    before = AppointmentNoticeWorker.jobs.size
    staff_booking
    invitation_log = Log.where(action: "appointment.invited").sole
    assert_equal [ [ invitation_log.id ] ], AppointmentNoticeWorker.jobs.drop(before).pluck("args")
    assert_nil NOTICE.reminder_at(invitation_log, @row.invitation_due)
    accept_staff_order
    Appointments::Materials.confirm!(@admin, @row.id, version: version, required: [ 1 ], to_view: [ 1 ])
    due = Time.zone.iso8601(Appointments::Materials.current(@row.reload).fetch("due_at"))
    travel_to due + 1.second
    2.times { Appointments::Materials.follow_up! }
    assert_equal 1, Log.where(action: "appointment.material_overdue", target_id: @row.id).count
    assert_empty Log.where(action: Appointments::Materials::REMINDER)
    assert_empty @sent
  end

  private

  def queued
    staff_booking
    accept_staff_order
    AppointmentNoticeWorker.new.perform(Log.where(action: EVENT).sole.id)
    Notification.where(subject: @row, event: EVENT).sole
  end

  def deliver(notification)
    2.times { DELIVERY.new.perform(notification.id) }
    notification.reload
  end
end
