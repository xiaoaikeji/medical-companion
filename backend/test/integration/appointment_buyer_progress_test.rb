require "test_helper"
require "sidekiq/testing"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class AppointmentBuyerProgressTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Flow = Appointments::Completion
  PAID = "appointment.paid"
  STARTED = "appointment.started"
  COMPLETED = "appointment.completed"
  EVENTS = [ PAID, STARTED, COMPLETED ].freeze

  setup do
    @first_job = AppointmentNoticeWorker.jobs.size
    @admin = create_authorized_admin!(username: "progress_admin")
    @values[:service_version] = @service.lock_version
    @account = App.create!(provider: "wechat", app_type: "official_account", appid: "wxBuyerProgress", nickname: "榕城服务")
    apps = [ *@apps, @account ]
    confirm_platform!(*apps, operator: @admin)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ apps.map(&:appid) ] })
    apps.each do |app|
      configure_account(app)
      app.update!(verified_digest: AppConfiguration.new(app).digest(app.appsecret))
    end
    @buyer.user_apps.update_all(unionid: "buyer-progress")
    @fan = UserApp.create!(app: @account, user: @buyer, openid: "buyer-oa", unionid: "buyer-progress")
    @fan.create_official_account_fan!(subscribed: true, observed_at: Time.current)
    @source = @apps.first
    @source.with_lock { Appointments::NoticeAccount.new(@source).change!(@account.id.to_s, @admin) }
    @sent = []
    @stubs.get("/cgi-bin/template/get_all_private_template") do
      response_for(template_list: [ { template_id: "progress", title: "订单进度",
        content: "提示：{{thing1.DATA}}\n时间：{{time2.DATA}}\n状态：{{phrase3.DATA}}" } ])
    end
    @stubs.get("/cgi-bin/user/info") { response_for(openid: @fan.openid, subscribe: 1, unionid: @fan.unionid) }
    @stubs.post("/cgi-bin/message/template/send") do |env|
      @sent << JSON.parse(env.body)
      response_for(errcode: @result || 0, msgid: @sent.size)
    end
    EVENTS.each do |event|
      Notifications::TemplateMessages.new(@account).bind!(event: event, template_id: "progress", actor: @admin,
        revision: Notifications::AccountConfiguration.new(@account).revision,
        mapping: { thing1: "tip", time2: "occurred_at", phrase3: "status" })
    end
  end

  test "the original template list exposes only three new switches, all off after binding" do
    sign_in @admin
    get admins_template_messages_path(app_id: @account.id)
    assert_response :ok
    assert_select "tr[data-explicit-fields=true]", count: Appointments::BuyerNotice::LABELS.size
    EVENTS.each do |event|
      name = event.delete_prefix("appointment.")
      assert_select "tr[data-template-event='#{event}']" do
        assert_select "td", count: 6
        assert_select "[data-template-status]", text: "已绑定", count: 2
        assert_select "[data-notice-state]", text: "已关闭", count: 2
        assert_select "[data-importance-state]", text: "普通", count: 2
        assert_select "button[data-notice-field='notice_#{name}']", text: /开启/
        assert_select "button[data-notice-field='notice_important_#{name}']", text: /设为重要/
      end
    end
    assert_empty Notification.all
    assert_empty @sent
  end

  test "creation and prepay do not announce payment and the signed receipt is independent of an invitation" do
    enable(PAID)
    @row = submit
    assert_empty progress_jobs
    start(@row)
    assert_empty progress_jobs
    paid = Time.current.floor
    travel 2.minutes
    2.times do
      notify(@row, data(@row, time: paid))
      assert_response :success
    end
    assert_equal [ PAID ], progress_jobs.map(&:action)
    message = publish(PAID)
    Appointments::Dispatch.direct!(@row.id)
    assert_equal "invited", @row.reload.assignment["status"]
    assert_delivery(message, "已支付", paid)
    refute_match(/已接单|预约成功/, @sent.sole.to_json)
    assert_empty Notification.where(event: "appointment.accepted")
  end

  test "an accepted order invalidates an undelivered payment reminder" do
    enable(PAID)
    @row = submit
    start(@row)
    notify(@row, data(@row))
    message = publish(PAID)
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    deliver(message)
    assert_predicate message.reload, :disabled?
    assert_empty @sent
  end

  test "a payment awaiting reconciliation cannot trigger the paid event" do
    enable(PAID)
    @row = submit
    start(@row)
    receipt = data(@row)
    receipt["amount"]["payer_total"] -= 1
    notify(@row, receipt)
    assert_predicate @row.reload, :payment_review?
    assert_empty progress_jobs
    assert_empty Notification.all
  end

  test "coverage, acceptance, arrival and an incorrect code do not start service and rollback queues nothing" do
    enable(PAID, STARTED)
    @row = booked
    assert_equal "covered", @row.payment_status
    travel_to @at + 10.minutes
    confirmed(@row)
    code = read_code(@row)
    as_worker { assert_equal :incorrect, verify(@row, code.tr("0123456789", "1234567890")) }
    assert_empty progress_jobs
    Order.transaction(requires_new: true) do
      as_worker { assert_equal :started, verify(@row.reload, code) }
      assert_empty progress_jobs
      raise ActiveRecord::Rollback
    end
    assert_empty progress_jobs
    as_worker { assert_equal :started, verify(@row.reload, code) }
    assert_equal [ STARTED ], progress_jobs.map(&:action)
    assert_delivery(publish(STARTED), "服务中", Time.current)
    refute_includes @sent.sole.fetch("data").to_json, code
    assert_empty Notification.where(event: PAID)
  end

  test "an assisted start uses the same switch and stops at submission, before buyer confirmation" do
    enable(STARTED, COMPLETED)
    @row = booked
    travel_to @at + 10.minutes
    confirmed(@row)
    handle(@row, "assist")
    started = publish("appointment.assisted", STARTED)
    assert_equal "服务中", started.messages.sole.dig("content", "data", "phrase3", "value")
    submit_end
    assert_nil @row.completed_at
    assert_equal [ "appointment.assisted" ], progress_jobs.map(&:action)
    deliver(started)
    assert_predicate started.reload, :disabled?
    assert_empty @sent
    assert_equal :completed, Flow.confirm!(@b, @row.id, version: version)
    assert_equal :closed, Flow.confirm!(@b, @row.id, version: version)
    assert_delivery(publish("appointment.confirmed", COMPLETED), "已完成", @row.reload.completed_at)
  end

  test "a verified assisted start reaches the buyer without staff checks or notes" do
    enable(STARTED)
    @row = booked
    travel_to @at + 10.minutes
    confirmed(@row)
    handle(@row, "assist")
    assert_delivery(publish("appointment.assisted", STARTED), "服务中", Time.current)
    refute_includes @sent.sole.to_json, @row.reload.fulfillment.dig("assistance", "note")
  end

  test "only the official automatic completion triggers a final result and an important unknown stays with the order" do
    enable(COMPLETED)
    publish_rule(COMPLETED, true)
    serving
    submit_end
    due = Time.zone.iso8601(@row.fulfillment.fetch("completion_due_at"))
    travel_to due - 1.second
    Flow.recheck!(@row.id, automatic: true)
    assert_empty progress_jobs.where(action: "appointment.auto_completed")
    travel_to due
    2.times { Flow.recheck!(@row.id, automatic: true) }
    message = publish("appointment.auto_completed", COMPLETED)
    @result = -1
    2.times { deliver(message) }
    assert_equal 1, @sent.size
    assert_equal [ COMPLETED ], tasks.map(&:task_status)
    assert_equal @row.id, tasks.sole.id
  end

  test "an unresolved interruption is not completion and a partial finding has a neutral result" do
    enable(COMPLETED)
    serving
    interrupt
    assert_nil @row.reload.completed_at
    assert_empty progress_jobs.where(action: "appointment.partial")
    resolve("partial", refund: "0", commission: "0")
    assert_delivery(publish("appointment.partial", COMPLETED), "已处理", @row.reload.completed_at)
    assert_includes @sent.sole.to_json, "提前结束，已处理"
    refute_includes @sent.sole.to_json, "已完成"
  end

  test "correcting an accidental start is not a partial completion" do
    enable(STARTED, COMPLETED)
    serving
    message = publish(STARTED)
    interrupt
    resolve("not_started", responsibility: "platform")
    assert_equal "cancelled", @row.reload.status
    assert_nil @row.completed_at
    deliver(message)
    assert_empty @sent
    assert_empty Notification.where(event: COMPLETED)
  end

  test "binding alone does not enable progress and opening a switch cannot replay old service" do
    serving
    log = progress_jobs.where(action: STARTED).sole
    2.times { AppointmentNoticeWorker.new.perform(log.id) }
    enable(STARTED)
    AppointmentNoticeWorker.new.perform(log.id)
    assert_empty Notification.all
    assert_equal "订单提醒未启用", Log.where(action: "notification.order_skipped").sole.details["reason"]
  end

  test "a rejected start is no longer eligible for automatic retry after submission" do
    enable(STARTED)
    publish_rule("retry_minutes", [ 1 ])
    serving
    message = publish(STARTED)
    @result = 42001
    deliver(message)
    assert_equal 1.minute.from_now, message.reload.scheduled_at
    submit_end
    deliver(message)
    assert_predicate message.reload, :disabled?
    assert_equal 1, @sent.size
    assert_empty tasks
  end

  test "closing and reopening the completed switch does not revive a partial finding" do
    enable(COMPLETED)
    serving
    interrupt
    resolve("partial", refund: "0", commission: "0")
    message = publish("appointment.partial", COMPLETED)
    switch(COMPLETED, "0")
    switch(COMPLETED, "1")
    deliver(message)
    assert_predicate message.reload, :disabled?
    assert_empty @sent
  end

  test "a mismatched completion log cannot substitute for the actual buyer confirmation" do
    enable(COMPLETED)
    serving
    submit_end
    Flow.confirm!(@a, @row.id, version: version)
    log = progress_jobs.where(action: "appointment.confirmed").sole
    @row.reload
    [ { actor_id: @other.id }, { action: "appointment.auto_completed", source: "system", actor_type: nil, actor_id: nil },
      { status: "failed" }, { details: { "order_no" => "wrong" } } ].each do |attributes|
      refute Appointments::InvitationNotice.current_buyer_event?(@row, Log.find(log.id).tap { |copy| copy.assign_attributes(attributes) })
    end
    assert_delivery(publish("appointment.confirmed", COMPLETED), "已完成", @row.completed_at)
  end

  test "the original buyer must still follow the account even for a completed order" do
    enable(COMPLETED)
    serving
    submit_end
    Flow.confirm!(@a, @row.id, version: version)
    message = publish("appointment.confirmed", COMPLETED)
    @fan.official_account_fan.update!(subscribed: false)
    deliver(message)
    assert_predicate message.reload, :disabled?
    assert_empty @sent
  end

  test "ordinary unknown result and a paid supplement never create buyer progress tasks" do
    enable(PAID, STARTED)
    publish_rule(STARTED, false)
    serving
    @result = -1
    deliver(publish(STARTED))
    assert_equal 1, @sent.size
    assert_empty tasks
    extra = settle(reserve)
    assert_predicate extra, :supplement?
    assert_empty progress_jobs.where(action: PAID)
    assert_empty Notification.where(event: PAID)
  end

  private

  def enable(*events)
    events.each { |event| switch(event, "1") }
  end

  def switch(event, value)
    name = Directory::Change::NOTICE_EVENTS.key(event)
    record = Setting.find_or_initialize_by(key: "notifications")
    Directory::Change.new(actor: @admin, revision: Directory::Change.revision(name, record, nil)).setting(name, value)
  end

  def publish_rule(event, value)
    rules = Directory::BuyerNoticeRules
    token = rules.read(actor: @admin).fetch(event).token
    rules.publish!(actor: @admin, edits: { event => { token: token, value: value } })
  end

  def progress_jobs
    ids = AppointmentNoticeWorker.jobs.drop(@first_job).map { |job| job["args"].first }
    Log.where(id: ids, target_id: @row.id, target_type: "Order", action: Appointments::BuyerProgress::ACTIONS.keys)
  end

  def publish(action, event = action)
    log = progress_jobs.where(action: action).sole
    assert_equal 1, AppointmentNoticeWorker.jobs.drop(@first_job).count { |job| job["args"] == [ log.id ] }
    2.times { AppointmentNoticeWorker.new.perform(log.id) }
    message = Notification.where(subject: @row, event: event).sole
    assert_equal log.id, message.payload.dig("target", "order_notice", "event_id")
    assert_equal @fan.id, message.payload.dig("target", "user_app_id")
    message
  end

  def deliver(message)
    Rails.cache.write(direct_token_key(@account), @account.appid)
    Notifications::Delivery.run(message.id)
  end

  def assert_delivery(message, status, time)
    2.times { deliver(message) }
    assert_equal "sent", message.reload.status, message.error_message
    body = @sent.sole
    assert_equal @fan.openid, body.fetch("touser")
    assert_equal status, body.dig("data", "phrase3", "value")
    assert_equal time.strftime("%Y年%m月%d日 %H:%M"), body.dig("data", "time2", "value")
    [ @patient.name, @patient.phone, @patient.id_number, @hospital.name, @worker.nickname, @values[:contact][:phone] ].each do |secret|
      refute_includes [ body, message.payload ].to_json, secret
    end
  end

  def submit_end
    travel_to @at + 5.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    @row.reload
  end

  def interrupt
    travel 10.minutes
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
  end

  def resolve(result, **params)
    Flow.handle!(@desk, @row.id, version: version, decision: result, checks: %w[parties service],
      note: "已向双方核对实际情况", **params)
  end

  def tasks = Admins::BuyerNoticeTasks.new(Admins::UserAccess.new(@desk)).rows(order_id: @row.id)
end
