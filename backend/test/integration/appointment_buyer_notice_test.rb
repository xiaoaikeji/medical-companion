require "test_helper"
require "sidekiq/testing"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"
require_relative "../support/wechat_http_test"

class AppointmentBuyerNoticeTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include WechatHttpTest

  EVENT = "appointment.accepted"
  NOTICE = Appointments::InvitationNotice
  ACCOUNT = Appointments::NoticeAccount
  TEMPLATE = Notifications::TemplateMessages
  MAPPING = { thing1: "tip", time2: "occurred_at", phrase3: "status" }.freeze

  setup do
    install_wechat_stubs
    prepare_appointments
    @admin = create_authorized_admin!(username: "notice_admin")
    sign_in @admin
    @session = appointment_session(@apps.last, @worker)
    @one, @two = %w[榕城服务 江南服务].map.with_index do |name, i|
      App.create!(provider: "wechat", app_type: "official_account", appid: "wxPatientService#{i}", nickname: name)
    end
    all = [ *@apps, @one, @two ]
    confirm_platform!(*all, operator: @admin)
    @sharing = Setting.create!(key: "wechat", settings: { unionid_app_groups: [ all.map(&:appid) ] })
    all.each do |app|
      configure_account(app)
      app.update!(verified_digest: AppConfiguration.new(app).digest(app.appsecret))
    end
    @switch = Setting.create!(key: "notifications", settings: { events: { EVENT => { enabled: true } } })
    @buyer.user_apps.update_all(unionid: "owner-union")
    @fan, @second = [ @one, @two ].map do |app|
      identity = UserApp.create!(app: app, user: @buyer, openid: "fan-#{app.id}", unionid: "owner-union")
      identity.create_official_account_fan!(subscribed: true, observed_at: Time.current)
      identity
    end
    @sent = []
    @stubs.get("/cgi-bin/template/get_all_private_template") do |env|
      response_for(template_list: [ { template_id: "template-#{env.params['access_token']}", title: "订单进度",
        content: @new_content || "提示：{{thing1.DATA}}\n时间：{{time2.DATA}}\n状态：{{phrase3.DATA}}" } ])
    end
    @stubs.get("/cgi-bin/user/info") do |env|
      @during_lookup&.call
      if @denied
        response_for(errcode: 48001)
      else
        response_for(openid: env.params["openid"], subscribe: @unfollow ? 0 : 1, unionid: @remote_union || "owner-union")
      end
    end
    @stubs.post("/cgi-bin/message/template/send") do |env|
      @sent << [ env.params["access_token"], JSON.parse(env.body) ]
      @during_send&.call
      response_for(errcode: @result || 0, msgid: @sent.size)
    end
  end

  teardown { remove_wechat_stubs }

  test "only global super admins can select a verified account and stale edits cannot replace it" do
    source = @apps.first
    get edit_admins_app_path(source)
    assert_response :success
    assert_select "#app_order_notice_account_id option", count: 3
    assert_select "#app_order_notice_account_id option", "未设置"
    assert_select "#app_order_notice_account_id option", @one.nickname
    revision = AppConfiguration.new(source).revision
    save(source, @one, revision)
    assert_response :see_other
    audit = Log.find_by!(action: "app.update", target_id: source.id)
    assert_equal [ "订单通知公众号" ], audit.details["fields"]
    assert_equal "订单通知公众号", OperationLogDetails.for(audit).rows["变更字段"]
    get admins_operation_log_path(audit)
    assert_response :ok
    assert_includes response.body, "订单通知公众号"
    assert_not_includes response.body, source.appsecret
    extra = audit.dup
    extra.details = { "fields" => [ "订单通知公众号", "unknown_attribute" ], "private" => "hidden" }
    projected = OperationLogDetails.for(extra)
    assert_equal [ "订单通知公众号" ], projected.rows.values
    assert projected.omitted
    save(source, @two, revision)
    assert_response :unprocessable_content
    assert_equal @one, ACCOUNT.new(source.reload).account
    @two.update!(status: "disabled")
    save(source, @two)
    assert_response :unprocessable_content
    save(source, nil)
    assert_response :see_other
    assert_nil ACCOUNT.new(source.reload).account
    @sharing.update!(settings: {})
    save(source, @one)
    assert_response :unprocessable_content
    Setting.find_by!(key: "admin_user_access:#{@admin.id}").update!(settings: {})
    save(source, @one)
    assert_response :forbidden
    get admins_template_messages_path(app_id: @one.id)
    assert_response :forbidden
    assert_raises(Notifications::Error) { bind(@one) }
  end

  test "only buyer events accept explicit compatible fields and no generic template recipient is allowed" do
    get admins_template_messages_path(app_id: @one.id)
    assert_response :success
    assert_select "[data-explicit-fields='true']", count: Appointments::BuyerNotice::LABELS.size
    assert_select "#unbind-template-appointment-accepted-confirm"
    assert_nil TEMPLATE.guess(EVENT, "thing1", "进度提示")
    assert_raises(Notifications::Error) { bind(@one, "appointment.invited") }
    assert_raises(Notifications::Error) { bind(@one, EVENT, MAPPING.merge(time2: "tip")) }
    assert_raises(Notifications::Error) { bind(@one, EVENT, MAPPING.merge(thing1: "phone")) }
    bind(@one)
    assert_raises(Notifications::Error) do
      TEMPLATE.new(@one).deliver(event: EVENT, subject: @one, data: {}, recipients: [ @fan ], idempotency_key: "other")
    end
  end

  test "a family booking paid through another app uses only the original buyer and the selected account" do
    configure
    select_sender(@apps.last, @two)
    bind(@two)
    order = accept
    assert_equal @apps.first.id, order.app_id
    assert_equal @patient.id, order.patient_id
    row = publish
    assert_equal row, publish
    assert_equal @fan.id, row.payload.dig("target", "user_app_id")
    2.times { Notifications::Delivery.run(row.id) }
    assert_equal "sent", row.reload.status
    account, body = @sent.sole
    assert_equal @one.appid, account
    assert_equal @fan.openid, body.fetch("touser")
    assert_equal "已接单", body.dig("data", "phrase3", "value")
    assert_equal %w[client_msg_id data template_id touser], body.keys.sort
    [ @patient.name, @patient.phone, @patient.id_number, @buyer.nickname, @values[:contact][:phone], @hospital.name,
      @worker.nickname, @fan.unionid ].each { |secret| refute_includes [ body, row.payload ].to_json, secret }
    refute_includes row.payload.to_json, @fan.openid
    assert_equal({ "events" => { EVENT => { "enabled" => true } } }, @switch.reload.settings)
    assert_equal 1, Notification.count
  end

  test "two mini programs can share the same sender without changing the buyer" do
    configure
    select_sender(@apps.last, @one)
    accept(@b)
    assert_equal @apps.last.id, publish.subject.app_id
    Notifications::Delivery.run(publish.id)
    assert_equal @fan.openid, @sent.sole.last["touser"]
  end

  test "a copied target or a template without an order proof cannot bypass the original node" do
    configure
    accept
    row = publish
    targets = [ row.payload["target"], row.payload["target"].except("order_notice"), row.payload["target"].merge("user_app_id" => @second.id) ]
    targets.each.with_index do |target, i|
      copy = Notifications.dispatch(event: EVENT, subject: row.subject, target: target, messages: row.messages, idempotency_key: "copy#{i}")
      Notifications::Delivery.run(copy.id)
      assert_predicate copy.reload, :disabled?
    end
    assert_empty @sent
    Notifications::Delivery.run(row.id)
    assert_equal 1, @sent.size
  end

  test "no fallback to a followed account without a selection and no replay after binding" do
    bind(@one)
    accept
    2.times { assert_equal :pending, publish }
    select_sender(@apps.first, @two)
    assert_equal :pending, publish
    assert_empty Notification.all
    skip = Log.where(action: "notification.order_skipped").sole
    assert_includes skip.details["reason"], "未指定"
    refute_includes skip.details.to_json, @buyer.nickname
  end

  test "event without explicit enablement never queues even with a valid binding" do
    configure
    @switch.update!(settings: {})
    accept
    assert_equal :pending, publish
    assert_empty Notification.all
  end

  test "conflicting accounts never share a reminder" do
    configure
    UserApp.for_app(@apps.first).find_by!(user: @other).update!(unionid: @fan.unionid)
    accept
    assert_equal :pending, publish
    assert_empty Notification.all
  end

  {
    "cancelled" => -> { @order.reload.update!(status: "cancelled") },
    "switch off" => -> { @switch.update!(settings: {}) },
    "account replaced" => -> { select_sender(@apps.first, @two) },
    "account restored" => -> { select_sender(@apps.first, nil); select_sender(@apps.first, @one) },
    "same template rebound" => -> { bind(@one) },
    "template removed" => -> { TEMPLATE.new(@one).unbind!(event: EVENT, revision: revision(@one), actor: @admin) },
    "template modified" => -> { @new_content = "变更：{{thing1.DATA}}" },
    "buyer disabled" => -> { @buyer.update!(status: "disabled") },
    "source disabled" => -> { @apps.first.reload.update!(status: "disabled") },
    "account revoked" => -> { @one.create_app_authorization!(revoked_at: Time.current) },
    "account mismatch" => -> { @one.create_app_authorization!(original_id: "gh_other") },
    "identity disabled" => -> { @fan.update!(status: "disabled") },
    "recipient identifier changed" => -> { UserApp.where(id: @fan.id).update_all(openid: "new-local-id") },
    "owner identifier changed" => -> { UserApp.for_app(@apps.first).where(user: @buyer).update_all(openid: "new-source-id") },
    "identifier changed during remote check" => -> { @during_lookup = -> { UserApp.where(id: @fan.id).update_all(openid: "late-local-id") } },
    "local unfollow" => -> { @fan.official_account_fan.update!(subscribed: false) },
    "remote unfollow" => -> { @unfollow = true },
    "different identity" => -> { @remote_union = "not-owner" },
    "permission denied" => -> { @denied = true },
    "platform changed" => -> { @one.update!(open_platform_account: nil) },
    "shared login revoked" => -> { @sharing.update!(settings: {}) },
    "withdrawn during remote check" => -> { @during_lookup = -> { select_sender(@apps.first, nil) } }
  }.each do |name, mutate|
    test "before send checks #{name} and never forwards stale notices" do
      configure
      @order = accept
      row = publish
      instance_exec(&mutate)
      Notifications::Delivery.run(row.id)
      assert_equal "已跳过", row.reload.status_label
      assert_empty row.retryable_ids
      assert_predicate row.error_message, :present?
      assert_empty @sent
      publish
      assert_equal 1, Notification.count
    end
  end

  test "unknown result cannot be sent twice" do
    configure
    accept
    row = publish
    @result = -1
    2.times { Notifications::Delivery.run(row.id) }
    assert_predicate row.reload, :uncertain?
    assert_raises(Notifications::Error) { Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin) }
    assert_equal 1, @sent.size
  end

  test "explicit rejection can only retry after all checks and never after unfollow" do
    configure
    accept
    row = publish
    @result = 45015
    Notifications::Delivery.run(row.id)
    assert_equal [ "template" ], row.reload.retryable_ids
    @fan.official_account_fan.update!(subscribed: false)
    Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin)
    Notifications::Delivery.run(row.id)
    assert_equal "已跳过", row.reload.status_label
    assert_equal 1, @sent.size
  end

  test "a settled material request cancels its original notification" do
    configure
    bind(@one, "appointment.material_needed")
    @switch.update!(settings: { events: { "appointment.material_needed" => { enabled: true } } })
    order = accept
    Appointments::Materials.confirm!(@admin, order.id, version: order.reload.lock_version, required: [ 1 ], to_view: [ 1 ])
    row = NOTICE.publish(Log.find_by!(action: "appointment.material_needed").id)
    Appointments::Materials.confirm!(@admin, order.id, version: order.reload.lock_version, required: [], to_view: [])
    Notifications::Delivery.run(row.id)
    assert_predicate row.reload, :disabled?
    assert_empty @sent
  end

  test "retaining the worker across a reschedule invalidates even a delayed first acceptance job" do
    enable_events(EVENT, "appointment.change_proposed", "appointment.change_applied")
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 60))
    @taker.update!(profile: { schedule: { weekly: (1..7).index_with { [ { start: "08:00", end: "21:00" } ] } } })
    row = accept
    attempt = row.assignment["attempt_no"]
    change = Appointments::Change
    at = @at + 1.day
    change.request!(@b, row.id, version: row.lock_version, kind: "reschedule", at: at)
    option = change.options(@admin, row.id, version: row.reload.lock_version, at: at).sole
    change.propose!(@admin, row.id, version: row.lock_version, ticket: option.ticket)
    proposal = notify_buyer("appointment.change_proposed")
    answer = change.receive!(@a, row.id, version: row.reload.lock_version)
    change.respond!(@b, row.id, version: answer[:version], decision: :agree)
    assert_equal attempt, row.reload.assignment["attempt_no"]
    assert_nil publish
    assert_includes Log.find_by!(action: "notification.order_skipped").details["reason"], "失效"
    Notifications::Delivery.run(proposal.id)
    assert_predicate proposal.reload, :disabled?
    applied = notify_buyer("appointment.change_applied")
    Notifications::Delivery.run(applied.id)
    assert_equal "已变更", @sent.sole.last.dig("data", "phrase3", "value")
  end

  test "worker exit notices only use the buyer route once and exclude the worker opinion" do
    enable_events("appointment.exit_approved", "appointment.exit_rejected")
    row = accept
    { "reject" => "rejected", "approve" => "approved" }.each do |operation, result|
      row.reload
      as_worker { Appointments::Change.exit!(@session, row.id, **current(row), reason: "临时有事") }
      Appointments::Change.resolve!(@admin, row.id, version: row.reload.lock_version, operation: operation, note: "已协调处理")
      message = notify_buyer("appointment.exit_#{result}")
      Notifications::Delivery.run(message.id)
      assert_equal "sent", message.reload.status
    end
    assert_equal [ @fan.openid, @fan.openid ], @sent.map { |_, data| data["touser"] }
    refute_includes @sent.to_json, "临时有事"
    refute_includes @sent.to_json, "已协调处理"
  end

  test "the deadline reminder only reaches the current request while there is time to respond" do
    event = Appointments::Materials::REMINDER
    enable_events(event)
    @settings.update!(settings: @settings.settings.merge("material_minutes" => 60))
    @switch.update!(settings: { events: { event => { enabled: true, lead_minutes: 10 } } })
    row = accept
    Appointments::Materials.confirm!(@admin, row.id, version: row.lock_version, required: [ 1 ], to_view: [ 1 ])
    due = Time.zone.iso8601(Appointments::Materials.current(row.reload).fetch("due_at"))
    travel_to(due - 10.minutes, with_usec: true)
    Appointments::Materials.follow_up!
    message = notify_buyer(event)
    travel_to(due + 1.second)
    Notifications::Delivery.run(message.id)
    assert_predicate message.reload, :disabled?
    assert_empty @sent
  end

  test "submitted service only prompts for confirmation while it is pending" do
    enable_events("appointment.submitted")
    @desk = @admin
    @service.update!(rules: @service.rules.merge("required_documents" => []))
    row = booked
    travel_to(@at + 5.minutes)
    confirmed(row.reload)
    as_worker { assert_equal :started, verify(row, read_code(row)) }
    travel_to(@at + 70.minutes)
    as_worker { Appointments::Completion.submit!(@session, row.id, **current(row.reload)) }
    message = notify_buyer("appointment.submitted")
    travel_to(25.hours.from_now)
    Notifications::Delivery.run(message.id)
    assert_predicate message.reload, :disabled?
    assert_empty @sent
  end

  test "delayed job does not switch to the newly selected account" do
    configure
    bind(@two)
    accept
    select_sender(@apps.first, @two)
    assert_equal :pending, publish
    assert_empty Notification.all
  end

  test "missing local follower is recorded without a template or a delivery" do
    configure
    @fan.official_account_fan.update!(subscribed: false)
    accept
    assert_equal :pending, publish
    assert_includes Log.find_by!(action: "notification.order_skipped").details["reason"], "取关"
    assert_empty Notification.all
  end

  test "a definite failure retains the original customer and node on a valid manual retry" do
    configure
    accept
    row = publish
    @result = 45015
    Notifications::Delivery.run(row.id)
    Notifications.retry_failed!(row.reload, ids: [ "template" ], actor: @admin)
    @result = 0
    Notifications::Delivery.run(row.id)
    assert_equal "sent", row.reload.status
    assert_equal 2, @sent.size
    assert_equal @sent.first, @sent.last
    assert_equal 1, row.results.sole["history"].size
  end

  test "an old accepted event first picked up after opening the switch cannot be backfilled" do
    @switch.update!(settings: {})
    configure
    accept
    toggle("1")
    assert_equal :pending, publish
    assert_empty Notification.all
    assert_includes Log.find_by!(action: "notification.order_skipped").details["reason"], "不补发"
  end

  test "even at the same timestamp switching off and on invalidates the pending job" do
    travel_to 1.second.from_now
    configure
    accept
    message = publish
    toggle("0")
    toggle("1")
    Notifications::Delivery.run(message.id)
    assert_predicate message.reload, :disabled?
    assert_empty @sent
    assert_empty message.retryable_ids
  end

  test "buyer notice policy cannot enable a switch, invalidate a queued notice or revive it after closing" do
    configure
    accept
    message = publish
    proof = message.payload.dig("target", "order_notice")
    rules = Directory::BuyerNoticeRules
    state = rules.read(actor: @admin)
    rules.publish!(actor: @admin, edits: { EVENT => { token: state.fetch(EVENT).token, value: true },
      "retry_minutes" => { token: state.fetch("retry_minutes").token, value: [ 2, 8 ] } })
    assert_empty @sent
    assert_equal proof, message.reload.payload.dig("target", "order_notice")
    Appointments::BuyerNotice.check!(message)
    assert_equal 1, Notification.count
    toggle("0")
    newer = rules.read(actor: @admin)
    rules.publish!(actor: @admin, edits: { EVENT => { token: newer.fetch(EVENT).token, value: false } })
    assert_equal false, @switch.reload.settings.dig("events", EVENT, "enabled")
    toggle("1")
    Notifications::Delivery.run(message.id)
    assert_predicate message.reload, :disabled?
    assert_empty @sent
    assert_equal 1, Notification.count
  end

  test "opening through buyer notice settings sends a new event only through B and unrelated switches do not invalidate it" do
    @switch.update!(settings: {})
    select_sender(@apps.first, @one)
    select_sender(@apps.last, @two)
    bind(@one)
    bind(@two)
    toggle("1")
    accept(@b)
    message = publish
    toggle("1", "notice_submitted")
    Notifications::Delivery.run(message.id)
    assert_equal "sent", message.reload.status
    assert_equal @two.appid, @sent.sole.first
    assert_equal @second.openid, @sent.sole.last.fetch("touser")
    refute_includes message.payload.to_json, @second.openid
  end

  test "closing and reopening after rejection blocks the queued retry" do
    configure
    accept
    message = publish
    @result = 45015
    Notifications::Delivery.run(message.id)
    Notifications.retry_failed!(message.reload, ids: [ "template" ], actor: @admin)
    toggle("0")
    toggle("1")
    Notifications::Delivery.run(message.id)
    assert_predicate message.reload, :disabled?
    assert_equal 1, @sent.size
  end

  test "buyer retry preserves the original node and observed intervals and exhausts once" do
    row = retry_node([ 3, 1 ])
    state = @order.reload.attributes
    @result = 42001
    attempt(row)
    assert_equal "token_rejected", row.results.sole["evidence"]
    assert_equal "retryable", row.results.sole["buyer_state"]
    assert_equal 3.minutes.from_now, row.scheduled_at
    get admins_notification_path(row)
    assert_response :success
    assert_select "input[name=notice_attempt][value='1']"
    assert_includes response.body, "等待自动重试"
    travel 179.seconds
    attempt(row)
    assert_equal 1, @sent.size
    assert_empty Appointments::BuyerNoticeRetry.scheduled
    change_rule(EVENT, false)
    travel 1.second
    @result = 40014
    Sidekiq::Testing.fake! do
      Notifications::DeliveryWorker.jobs.clear
      2.times { Notifications::DeliveryWorker.new.perform }
      Notifications::DeliveryWorker.drain
    end
    assert_equal 2, @sent.size
    assert_equal 1.minute.from_now, row.reload.scheduled_at
    assert_equal 1, row.results.sole["automatic_count"]
    travel 1.minute
    2.times { attempt(row) }
    result = row.results.sole
    assert_equal "exhausted", result["buyer_state"]
    assert_nil row.scheduled_at
    assert_equal 2, result["automatic_count"]
    assert_equal %w[initial automatic], result["history"].pluck("attempt_kind")
    assert_equal [ 42001, 40014 ], result["history"].map { |r| r.dig("response", "errcode") }
    assert_equal 3, @sent.size
    assert_equal 1, @sent.uniq.size
    assert_equal row.id, publish.id
    assert_equal state, @order.reload.attributes
  end

  test "buyer retry distinguishes an unsent preflight from an uncertain send" do
    row = retry_node([ 2 ])
    @during_lookup = -> { raise Faraday::TimeoutError }
    attempt(row)
    assert_equal "preflight", row.results.sole["evidence"]
    assert_empty @sent
    @during_lookup = nil
    @during_send = -> { raise Faraday::ConnectionFailed, "lost" }
    travel_to row.scheduled_at
    2.times { attempt(row) }
    assert_equal 1, @sent.size
    assert_equal "unknown", row.results.sole["buyer_state"]
    assert_predicate row, :uncertain?
    assert_notice_count(0)
    assert_nil row.scheduled_at
    assert_empty row.retryable_ids
  end

  test "buyer retry pauses a changed schedule even when switched back and never restarts it" do
    row = retry_node([ 1, 2 ])
    @result = 40014
    attempt(row)
    travel_to row.scheduled_at
    attempt(row)
    change_rule("retry_minutes", [ 5 ])
    change_rule("retry_minutes", [ 1, 2 ])
    travel_to row.scheduled_at
    2.times { attempt(row) }
    assert_equal "paused", row.results.sole["buyer_state"]
    assert_equal 1, row.results.sole["automatic_count"]
    assert_equal "token_rejected", row.results.sole["history"].last["evidence"]
    assert_nil row.scheduled_at
    assert_equal 2, @sent.size
  end

  test "buyer retry rechecks schedule during preflight before posting" do
    row = retry_node([ 1 ])
    @result = 42001
    attempt(row)
    travel_to row.scheduled_at
    @during_lookup = -> { change_rule("retry_minutes", []) }
    attempt(row)
    assert_equal "paused", row.results.sole["buyer_state"]
    assert_nil row.scheduled_at
    assert_equal 1, @sent.size
  end

  test "buyer retry respects manual work and rejects a stale form without losing the remaining retry" do
    row = retry_node([ 1 ])
    @result = 40014
    attempt(row)
    path = retry_failed_admins_notification_path(row)
    old = { message_ids: [ "template" ], notice_attempt: row.attempt_count }
    post path, params: old
    assert_equal "pending", row.reload.status
    assert_nil row.scheduled_at
    attempt(row)
    assert_equal "manual", row.results.sole["attempt_kind"]
    assert_equal 0, row.results.sole["automatic_count"]
    post path, params: old
    assert_equal "failed", row.reload.status
    assert_equal 1, Log.where(action: "notification.retry", status: "success").count
    travel_to row.scheduled_at
    @result = 0
    2.times { attempt(row) }
    assert_equal 3, @sent.size
    assert_equal "accepted", row.results.sole["buyer_state"]
    assert_equal 1, row.results.sole["automatic_count"]
    assert_nil row.scheduled_at
    assert_equal %w[initial manual], row.results.sole["history"].pluck("attempt_kind")
  end

  test "manual buyer resend without automatic rules rejects missing and stale attempts" do
    configure
    accept
    row = publish
    @result = 42001
    attempt(row)
    path = retry_failed_admins_notification_path(row)
    get admins_notification_path(row)
    assert_select "input[name=notice_attempt][value=?]", row.attempt_count.to_s, count: 1
    old = { message_ids: [ "template" ], notice_attempt: row.attempt_count }
    post path, params: old.except(:notice_attempt)
    assert_equal "failed", row.reload.status
    post path, params: old
    assert_equal "pending", row.reload.status
    attempt(row)
    post path, params: old
    assert_equal "failed", row.reload.status
    assert_equal 1, Log.where(action: "notification.retry", status: "success").count
    assert_nil row.scheduled_at
    assert_nil row.results.sole["buyer_state"]
    assert_nil row.results.sole["automatic_count"]
    assert_empty Appointments::BuyerNoticeRetry.scheduled
    assert_equal 2, @sent.size
  end

  test "manual buyer resend rechecks the actor and rolls back a failed audit without automatic rules" do
    configure
    accept
    row = publish
    @result = 45015
    attempt(row)
    original = row.attributes
    other = create_authorized_admin!(username: "old_manager")
    grant = Setting.find_by!(key: "admin_user_access:#{other.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.first.id ]))
    assert_raises(Notifications::Error) { Notifications.retry_failed!(row, ids: [ "template" ], actor: other) }
    assert_equal original, row.reload.attributes
    fail_log = ->(log) { raise "audit" if log.action == "notification.retry" }
    begin
      Log.set_callback(:create, :before, fail_log)
      assert_raises(RuntimeError) { Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin) }
    ensure
      Log.skip_callback(:create, :before, fail_log)
    end
    assert_equal original, row.reload.attributes
    assert_equal 1, @sent.size
  end

  test "manual buyer resend cannot treat a missing or uncertain receipt as an explicit rejection" do
    configure
    accept
    row = publish
    @result = 45015
    attempt(row)
    original = row.results.sole
    [ nil, { "errcode" => -1 }, { "errcode" => 0 } ].each do |response|
      row.update!(response_data: row.response_data.merge("messages" => [ original.merge("response" => response) ]))
      assert_raises(Notifications::Error) { Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin) }
      assert_equal "failed", row.reload.status
    end
    assert_equal 1, @sent.size
  end

  test "manual buyer resend stops before lookup after revocation without creating an automatic retry" do
    configure
    accept
    row = publish
    @result = 42001
    attempt(row)
    failed = row.results
    other = create_authorized_admin!(username: "resender")
    Notifications.retry_failed!(row, ids: [ "template" ], actor: other)
    Setting.find_by!(key: "admin_user_access:#{other.id}").destroy!
    change_rule("retry_minutes", [ 1 ])
    @during_lookup = -> { flunk("must stop before profile lookup") }
    2.times { attempt(row) }
    assert_equal 1, @sent.size
    assert_equal failed, row.results
    assert_equal "failed", row.status
    assert_nil row.scheduled_at
    assert_equal 1, Log.where(source: "job", action: "notification.retry", status: "failed", target_id: row.id).count
    @during_lookup = nil
    @result = 0
    Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin)
    attempt(row)
    assert_equal "sent", row.status
    assert_equal 2, @sent.size
  end

  test "manual buyer resend lost during preflight preserves the exhausted failure and follow up" do
    change_rule(EVENT, true)
    row = retry_node([ 1 ])
    @result = 42001
    attempt(row)
    travel_to row.scheduled_at
    attempt(row)
    assert_notice_count(1)
    failed = row.results
    other = create_authorized_admin!(username: "other_sender")
    Notifications.retry_failed!(row, ids: [ "template" ], actor: other)
    @during_lookup = -> { Setting.find_by!(key: "admin_user_access:#{other.id}").destroy! }
    @result = 0
    2.times { attempt(row) }
    assert_equal failed, row.results
    assert_equal 2, @sent.size
    assert_nil row.scheduled_at
    assert_notice_count(1)
  end

  test "manual buyer resend denial preserves the existing automatic deadline and quota" do
    row = retry_node([ 2 ])
    @result = 42001
    attempt(row)
    deadline = row.scheduled_at
    Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin)
    Setting.find_by!(key: "admin_user_access:#{@admin.id}").destroy!
    attempt(row)
    assert_equal deadline, row.scheduled_at
    assert_equal 0, row.results.sole["automatic_count"]
    assert_equal 1, @sent.size
    travel_to deadline
    @result = 0
    2.times { attempt(row) }
    assert_equal "sent", row.status
    assert_equal 1, row.results.sole["automatic_count"]
    assert_equal 2, @sent.size
  end

  test "manual buyer resend does not trust a previous audit for a legacy queued item" do
    configure
    accept
    row = publish
    @result = 45015
    attempt(row)
    Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin)
    attempt(row)
    failed = row.results.sole
    legacy = failed.except("attempt_kind").merge("status" => "pending",
      "history" => failed["history"] + [ failed.except("history", "message_id") ])
    row.update!(status: "pending", response_data: row.response_data.merge("messages" => [ legacy ]))
    attempt(row)
    assert_equal "failed", row.status
    assert_equal failed, row.results.sole
    assert_equal 2, @sent.size
  end

  test "manual buyer resend interrupted after posting remains unknown despite later revocation" do
    change_rule(EVENT, true)
    row = retry_node([])
    @result = 42001
    attempt(row)
    other = create_authorized_admin!(username: "interrupted_sender")
    Notifications.retry_failed!(row, ids: [ "template" ], actor: other)
    @during_send = -> { raise "interrupted" }
    assert_raises(RuntimeError) { attempt(row) }
    Setting.find_by!(key: "admin_user_access:#{other.id}").destroy!
    @during_send = nil
    2.times { attempt(row) }
    assert_equal "unknown", row.results.sole["buyer_state"]
    assert_predicate row, :uncertain?
    assert_empty row.retryable_ids
    assert_equal 2, @sent.size
    assert_notice_count(1)
  end

  test "buyer retry never promotes old pending or failed receipts to automatic work" do
    configure
    accept
    row = publish
    change_rule("retry_minutes", [ 1 ])
    @result = 42001
    2.times { attempt(row) }
    assert_equal 1, @sent.size
    assert_nil row.scheduled_at
    assert_nil row.results.sole["buyer_state"]
    change_rule(EVENT, true)
    assert_notice_count(0)
    assert_empty Appointments::BuyerNoticeRetry.scheduled
  end

  test "buyer retry interruption after an automatic send remains uncertain on restart" do
    row = retry_node([ 1, 2 ])
    @result = 40014
    attempt(row)
    travel_to row.scheduled_at
    @during_send = -> { raise "stopped" }
    assert_raises(RuntimeError) { attempt(row) }
    assert_equal "request_started", row.reload.results.sole["stage"]
    @during_send = nil
    travel 10.minutes
    2.times { attempt(row) }
    assert_equal 2, @sent.size
    assert_equal "unknown", row.results.sole["buyer_state"]
    assert_equal 1, row.results.sole["automatic_count"]
    assert_empty row.retryable_ids
    assert_nil row.scheduled_at
  end

  { 45015 => "rejected", 40001 => "rejected", -1 => "unknown" }.each do |code, state|
    test "buyer retry does not infer automatic permission from response #{code}" do
      row = retry_node([ 1 ])
      @result = code
      2.times { attempt(row) }
      assert_equal state, row.results.sole["buyer_state"]
      assert_equal 1, @sent.size
      assert_nil row.scheduled_at
    end
  end

  {
    "cancellation" => -> { @order.reload.update!(status: "cancelled") },
    "assignment" => -> { @order.reload.update!(details: @order.details.merge("assignment" => @order.assignment.merge("attempt_no" => "other"))) },
    "reopening" => -> { toggle("0"); toggle("1") },
    "change of sender" => -> { select_sender(@apps.first, @two) },
    "template change" => -> { @new_content = "新进度：{{thing1.DATA}}" },
    "revocation" => -> { @one.create_app_authorization!(revoked_at: Time.current) },
    "identity change" => -> { UserApp.where(id: @fan.id).update_all(openid: "other-identifier") },
    "unsubscribe" => -> { @unfollow = true }
  }.each do |name, mutate|
    test "buyer retry skips an obsolete event after #{name}" do
      row = retry_node([ 1 ])
      @result = 42001
      attempt(row)
      travel_to row.scheduled_at
      Rails.cache.write(direct_token_key(@one), @one.appid)
      instance_exec(&mutate)
      attempt(row)
      assert_equal "skipped", row.results.sole["buyer_state"]
      assert_nil row.scheduled_at
      assert_equal 1, @sent.size
      assert_empty row.retryable_ids
    end
  end

  test "notice desk shows exhausted attempts once to order handlers until the original manual retry succeeds" do
    change_rule(EVENT, true)
    row = retry_node([ 1 ])
    @result = 42001
    attempt(row)
    assert_notice_count(0)
    travel_to row.scheduled_at
    2.times { attempt(row) }
    assert_notice_count(1)
    change_rule(EVENT, false)
    desk = create_authorized_admin!(username: "notice_follow", role: "customer_service")
    sign_in desk
    filters = { desk: "notice", issue: EVENT, app_id: @order.app_id, q: @order.order_no }
    before = [ @order.reload.attributes, row.reload.attributes, Log.count ]
    get admins_root_path
    assert_select "[data-task=notice] strong", text: "1"
    get admins_tasks_path(filters)
    assert_response :ok
    assert_select "tbody tr", count: 1
    assert_select "tbody", /发送失败/
    link = css_select("tbody a").sole["href"]
    get link
    assert_response :ok
    assert_select "##{URI(link).fragment}", /服务人员已接单/
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    refute_includes response.body, admins_notification_path(row)
    refute_includes response.body, row.idempotency_key
    refute_includes response.body, @fan.openid
    assert_equal before, [ @order.reload.attributes, row.reload.attributes, Log.count ]
    get admins_notification_path(row)
    assert_response :forbidden
    post retry_failed_admins_notification_path(row), params: { message_ids: [ "template" ], notice_attempt: row.attempt_count }
    assert_response :forbidden
    assert_equal 2, @sent.size
    Notifications.retry_failed!(row, ids: [ "template" ], actor: @admin)
    @result = 0
    2.times { attempt(row) }
    get link
    assert_select "##{URI(link).fragment}", count: 0
    get admins_tasks_path(filters.merge(page: 2))
    assert_response :redirect
    follow_redirect!
    assert_select "tbody tr", count: 0
    assert_equal 3, @sent.size
    assert_equal before.first, @order.reload.attributes
  end

  test "notice desk requires a finished unknown result even with no retry schedule and respects revoked scopes" do
    change_rule(EVENT, true)
    configure
    @order = accept
    row = publish
    @during_send = -> { raise "stopped" }
    assert_raises(RuntimeError) { attempt(row) }
    assert_notice_count(0)
    @during_send = nil
    attempt(row)
    assert_notice_count(1)
    assert_nil row.scheduled_at
    assert_empty row.retryable_ids
    desk = create_authorized_admin!(username: "notice_help", role: "customer_service")
    sign_in desk
    get admins_tasks_path(desk: "notice")
    assert_select "tbody", /发送结果待核实/
    old = css_select("tbody a").sole["href"]
    get admins_tasks_path(desk: "notice", app_id: @apps.last.id)
    assert_select "tbody tr", count: 0
    grant = Setting.find_by!(key: "admin_user_access:#{desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.last.id ]))
    get old
    assert_response :not_found
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.first.id ], "user_ids" => [ @other.id ]))
    get admins_tasks_path(desk: "notice")
    assert_select "tbody tr", count: 0
    get old
    assert_response :not_found
    grant.destroy!
    get admins_tasks_path(desk: "notice")
    assert_response :forbidden
    get old
    assert_response :forbidden
    assert_equal 1, @sent.size
  end

  test "notice desk never backfills ordinary messages" do
    change_rule(EVENT, false)
    row = retry_node([])
    @result = 42001
    change_rule(EVENT, true)
    attempt(row)
    assert_equal "exhausted", row.results.sole["buyer_state"]
    assert_notice_count(0)
    assert_equal 1, @sent.size
  end

  test "notice desk requires the original publication and a complete receipt without taking a row lock" do
    change_rule(EVENT, true)
    row = retry_node([])
    @result = 42001
    attempt(row)
    locks = []
    hook = ->(*args) { locks << args.last[:sql] if args.last[:sql].match?(/FOR (?:NO KEY )?(?:UPDATE|SHARE)|pg_.*lock/i) }
    ActiveSupport::Notifications.subscribed(hook, "sql.active_record") { assert_notice_count(1) }
    assert_empty locks
    prior = row.response_data.deep_dup
    row.update!(response_data: prior.except("finished_at"))
    assert_notice_count(0)
    row.update!(response_data: prior.merge("messages" => [ prior["messages"].first.merge("automatic_count" => 4) ]))
    assert_notice_count(0)
    row.update!(response_data: prior)
    @one.create_app_authorization!(revoked_at: Time.current)
    assert_notice_count(0)
    assert_equal 1, @sent.size
  end

  test "notice desk rejects other failures and never grants work based on an error string" do
    change_rule(EVENT, true)
    row = retry_node([])
    @result = 45015
    attempt(row)
    assert_equal "rejected", row.results.sole["buyer_state"]
    assert_notice_count(0)
    assert_equal 1, @sent.size
  end

  test "notice desk keeps independent events and removes only invalidated nodes without sending" do
    material = "appointment.material_needed"
    enable_events(EVENT, material)
    [ EVENT, material ].each { |key| change_rule(key, true) }
    change_rule("retry_minutes", [])
    @order = accept
    row = publish
    @result = 40014
    attempt(row)
    Appointments::Materials.confirm!(@admin, @order.id, version: @order.reload.lock_version, required: [ 1 ], to_view: [ 1 ])
    request = notify_buyer(material)
    @result = -1
    attempt(request)
    assert_notice_count(2)
    assert_equal row.id, publish.id
    get admins_tasks_path(desk: "notice")
    assert_select "tbody tr", count: 2
    assert_equal 2, css_select("tbody a").map { |a| a["href"] }.uniq.size
    Appointments::Materials.confirm!(@admin, @order.id, version: @order.reload.lock_version, required: [], to_view: [])
    assert_notice_count(1)
    toggle("0")
    toggle("1")
    assert_notice_count(0)
    assert_equal 2, @sent.size
  end

  test "notice desk rechecks the actual sender and the original permission to use the account" do
    change_rule(EVENT, true)
    row = retry_node([])
    @result = 42001
    attempt(row)
    assert_notice_count(1)
    select_sender(@apps.first, @two)
    assert_notice_count(0)
    select_sender(@apps.first, @one)
    assert_notice_count(0)
    assert_equal 1, @sent.size
  end

  private

  def assert_notice_count(count)
    tasks = Admins::SharedTasks.new(Admins::UserAccess.new(@admin))
    assert_equal count, tasks.summary["notice"]
    assert_equal count, tasks.list(desk: "notice").count
  end

  def change_rule(key, value)
    rules = Directory::BuyerNoticeRules
    token = rules.read(actor: @admin).fetch(key).token
    rules.publish!(actor: @admin, edits: { key => { token: token, value: value } })
  end

  def retry_node(minutes)
    travel_to 1.second.from_now
    change_rule("retry_minutes", minutes)
    configure
    @order = accept
    publish
  end

  def attempt(row)
    Rails.cache.write(direct_token_key(@one), @one.appid)
    Notifications::Delivery.run(row.id)
    row.reload
  end

  def toggle(value, key = "notice_accepted")
    get admins_buyer_notices_path
    assert_response :ok
    token = css_select("input[name='buyer_token[#{key}]']").sole["value"]
    patch admins_buyer_notices_path, params: { buyer_rule: { key => value }, buyer_token: { key => token } }
    assert_redirected_to admins_buyer_notices_path
  end

  def enable_events(*events)
    select_sender(@apps.first, @one)
    events.each { |event| bind(@one, event) }
    @switch.update!(settings: { events: events.index_with { { enabled: true } } })
  end

  def notify_buyer(event)
    NOTICE.publish(Log.where(action: event).sole.id)
    Notification.where(event: event).sole
  end

  def configure
    select_sender(@apps.first, @one)
    bind(@one)
  end

  def save(source, account, revision = AppConfiguration.new(source.reload).revision)
    patch admins_app_path(source), params: { app: { revision: revision, order_notice_account_id: account&.id.to_s } }
  end

  def select_sender(source, account)
    source.with_lock { ACCOUNT.new(source).change!(account&.id.to_s, @admin) }
  end

  def revision(account) = Notifications::AccountConfiguration.new(account).revision

  def bind(account, event = EVENT, mapping = MAPPING)
    TEMPLATE.new(account).bind!(event: event, template_id: "template-#{account.appid}", mapping: mapping, revision: revision(account), actor: @admin)
  end

  def accept(session = @a)
    intake = Appointments::Intake.new(session)
    args = { key: "original", values: @values.merge(requested_taker_id: @taker.id) }
    ticket = intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
    order = intake.record!(**args, ticket: ticket)
    Appointments::Payment.new(@b).cover!(order.id, ticket: ticket)
    Appointments::Dispatch.direct!(order.id)
    order.reload
    as_worker do
      Appointments::Dispatch.respond!(@session, id: order.id, attempt: order.assignment["attempt_no"],
        version: order.lock_version, answer: :accept)
    end
    order.reload
  end

  def publish = NOTICE.publish(Log.find_by!(action: EVENT).id)
end
