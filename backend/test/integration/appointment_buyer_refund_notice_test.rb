require "test_helper"
require_relative "../support/appointment_buyer_refund"

Sidekiq.testing!(:fake)

class AppointmentBuyerRefundNoticeTest < ActionDispatch::IntegrationTest
  include AppointmentBuyerRefund

  Worker = AppointmentRefundNoticeWorker
  REQUEST = "appointment.refund_requested"
  SUCCESS = "appointment.refund_succeeded"
  FAILURE = "appointment.refund_failed"
  EVENTS = [ REQUEST, SUCCESS, FAILURE ].freeze

  setup do
    @start = Worker.jobs.size
    @original_jobs = AppointmentNoticeWorker.jobs.size
    @admin = create_authorized_admin!(username: "refund_notices")
    @account = App.create!(provider: "wechat", app_type: "official_account", appid: "wxBuyerRefund", nickname: "订单服务")
    apps = [ *@apps, @account ]
    confirm_platform!(*apps, operator: @admin)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ apps.map(&:appid) ] })
    apps.each do |app|
      configure_account(app)
      app.update!(verified_digest: AppConfiguration.new(app).digest(app.appsecret))
    end
    @buyer.user_apps.update_all(unionid: "refund-buyer")
    @fan = UserApp.create!(app: @account, user: @buyer, openid: "refund-oa", unionid: "refund-buyer")
    @fan.create_official_account_fan!(subscribed: true, observed_at: Time.current)
    @source = @apps.first
    @source.with_lock { Appointments::NoticeAccount.new(@source).change!(@account.id.to_s, @admin) }
    @deliveries = []
    @stubs.get("/cgi-bin/template/get_all_private_template") do
      response_for(template_list: [ { template_id: "refund", title: "进度提醒",
        content: "提示：{{thing1.DATA}}\n时间：{{time2.DATA}}\n状态：{{phrase3.DATA}}" } ])
    end
    @stubs.get("/cgi-bin/user/info") { response_for(openid: @fan.openid, subscribe: 1, unionid: @fan.unionid) }
    @stubs.post("/cgi-bin/message/template/send") do |env|
      @deliveries << JSON.parse(env.body)
      response_for(errcode: @result || 0, msgid: @deliveries.size)
    end
    EVENTS.each { |key| bind(key) }
  end

  test "three ordinary disabled rows follow the old thirteen and enabling cannot backfill an old application" do
    sign_in @admin
    get admins_template_messages_path(app_id: @account.id)
    assert_response :ok
    assert_select "tr[data-explicit-fields=true]", count: 16
    EVENTS.each do |key|
      assert_select "tr[data-template-event='#{key}']" do
        assert_select "[data-template-status]", text: "已绑定", count: 2
        assert_select "[data-notice-state]", text: "已关闭", count: 2
        assert_select "[data-importance-state]", text: "普通", count: 2
      end
    end
    paid_order
    cancel_order
    log = event("cancel_confirmed")
    assert_equal [ log.id ], jobs
    Worker.new.perform(log.id)
    assert_equal "订单提醒未启用", Log.where(action: "notification.order_skipped").sole.details["reason"]
    switch(REQUEST)
    Worker.new.perform(log.id)
    assert_empty notices
    assert_empty @deliveries
  end

  test "original assignee cancellation remains separate from the buyer and old missing numbers stay ineligible" do
    switch(REQUEST)
    paid_order
    Appointments::Dispatch.direct!(@row.id)
    as_worker { Appointments::Dispatch.respond!(@session, id: @row.id, **current(@row.reload), answer: :accept) }
    cancel_order
    log = event("cancel_confirmed")
    assert_equal 1, AppointmentNoticeWorker.jobs.drop(@original_jobs).count { |job| job["args"] == [ log.id ] }
    assert_equal :pending, AppointmentNoticeWorker.new.perform(log.id)
    assert_empty notices
    Worker.new.perform(copy(log, details: log.details.except("refund_no")).id)
    assert_empty notices
    message = publish(log, REQUEST)
    assert_equal "pending", @parent.reload.cancellation["notice"]
    assert_delivery(message, "申请已受理", "本笔退款申请已受理，请回原单查看进度")
    assert_equal @buyer.id, @fan.user_id
    refute_equal @worker.id, @fan.user_id
    assert_equal "requested", channel_item["status"]
    assert_equal 0, @sent
  end

  test "only committed registrations enqueue and a queue outage cannot undo cancellation" do
    switch(REQUEST)
    paid_order
    Order.transaction(requires_new: true) do
      cancel_order
      assert_empty jobs
      raise ActiveRecord::Rollback
    end
    assert_empty jobs
    @row = @parent.reload
    calls = []
    begin
      Worker.define_singleton_method(:perform_async) do |id|
        calls << id
        raise "queue unavailable"
      end
      cancel_order
    ensure
      Worker.singleton_class.remove_method(:perform_async)
    end
    assert_equal [ event("cancel_confirmed").id ], calls
    assert_equal "requested", channel_item["status"]
    assert_equal "cancelled", @row.status
    assert_empty notices
  end

  test "resumed cancellation sends only the actual reservation and review invalidates pending delivery" do
    switch(REQUEST)
    paid_order
    prior = { "payment_no" => @row.payment_no, "refund_no" => Payments.generate_number, "amount_cents" => 1000, "status" => "unknown" }
    @row.update!(refund_status: "processing", refund: { items: [ prior ] })
    cancel_order
    assert_empty jobs
    @row.update!(refund: { items: [ prior.merge("status" => "succeeded") ] }, refunded: 1000, refund_status: "partial")
    item = Appointments::CancellationRefund.resume!(@row.id)
    assert_equal item, Appointments::CancellationRefund.resume!(@row.id)
    @number = item.fetch("refund_no")
    message = publish(event("refund_reserved"), REQUEST)
    approve_cancellation
    deliver(message)
    assert_predicate message.reload, :disabled?
    assert_empty @deliveries
    assert_equal 1, jobs.size
  end

  test "a failed cancellation and its reapplication each keep their own stage and never promise a refund" do
    EVENTS.each { |key| switch(key) }
    paid_order
    cancel_order
    original = publish(event("cancel_confirmed"), REQUEST)
    approve_cancellation
    send_once { receipt("CLOSED") }
    assert_equal "closed", channel_item["issue"]
    assert_equal 1, jobs.size
    notice(receipt("CLOSED", cash: 0))
    assert_response :success
    failed = publish(event("refund_failed"), FAILURE)
    Appointments::RefundExecution.follow_up!(@desk, @row.id, version: version, refund_no: @number, action: "reapply")
    linked = publish(event("refund_reapplied"), REQUEST)
    assert_equal 3, [ original, failed, linked ].map { |row| node(row) }.uniq.size
    assert_delivery(failed, "终止未退款", "本笔退款已核实终止，未退款，请回原单查看")
    assert_delivery(linked, "申请已受理", "本笔退款申请已受理，请回原单查看进度")
    assert_equal 0, @row.reload.refunded
    assert_empty notices.where(event: SUCCESS)
  end

  test "two service refunds on the same order keep independent successes despite duplicate receipts and later applications" do
    EVENTS.each { |key| switch(key) }
    completed_service
    first = claim(6000)
    request = event("service_refund")
    review(first, amount: "41.01")
    Worker.new.perform(request.id)
    assert_empty notices
    send_once
    assert_equal [ request.id ], jobs
    settle_cash(4000)
    first_result = event("refund_succeeded")
    one = publish(first_result, SUCCESS)
    notice(receipt("SUCCESS", cash: 4000))
    assert_response :success
    Worker.new.perform(copy(first_result).id)
    assert_equal 1, notices.count
    @reference = @reference.next
    second = claim(3500)
    assert_delivery(publish(event("service_refund"), REQUEST), "申请已受理", "本笔退款申请已受理，请回原单查看进度")
    review(second)
    send_once
    settle_cash(3400)
    two = publish(event("refund_succeeded"), SUCCESS)
    refute_equal node(one), node(two)
    [ one, two ].each { |row| assert_delivery(row, "退款成功", "本笔退款成功，请回原单查看明细") }
    assert_equal 2, notices.where(event: SUCCESS).count
    assert_equal 2, @sent
    assert_equal 7601, @row.reload.refunded
    assert_empty notices.where(event: FAILURE)
  end

  test "rejection, unknown, abnormal and unconfirmed success are silent until verified service cash" do
    EVENTS.each { |key| switch(key) }
    completed_service
    review(claim(6000), decision: "reject")
    review(claim(5000))
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    lookup { receipt("ABNORMAL") }
    @runner.run!
    settle_cash(nil)
    assert_equal "cash", channel_item["issue"]
    assert_equal events("service_refund").order(:id).ids, jobs
    jobs.each { |id| Worker.new.perform(id) }
    assert_empty notices
    settle_cash(4998)
    message = publish(event("refund_succeeded"), SUCCESS)
    assert_delivery(message, "退款成功", "本笔退款成功，请回原单查看明细")
    assert_equal 1, notices.count
    assert_equal 1, @sent
  end

  test "service closure, linked request and an independent benefit difference use the right refund number" do
    EVENTS.each { |key| switch(key) }
    completed_service
    review(claim(15000))
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    failed = publish(event("refund_failed"), FAILURE)
    Appointments::ServiceRefundExecution.follow_up!(@desk, @row.id, version: version, refund_no: @number, action: "service_reapply")
    linked = publish(event("refund_reapplied"), REQUEST)
    refute_equal node(linked), node(failed)
    @reference = @reference.next
    review(@row.reload.service_refunds.last["refund_no"], commission: "100")
    send_once
    @row.reload.details["commission"]["status"] = "paid"
    @row.update_column(:details, @row.details)
    settle_cash(@amount)
    assert_includes channel_item.fetch("follow_up"), "commission"
    success = publish(event("refund_succeeded"), SUCCESS)
    assert_delivery(success, "退款成功", "本笔退款成功，请回原单查看明细")
    assert_delivery(failed, "终止未退款", "本笔退款已核实终止，未退款，请回原单查看")
  end

  test "overtime cash completion rechecks the exact segment and coalesces late checks" do
    EVENTS.each { |key| switch(key) }
    used_extra
    requested = publish(event("extra_refund"), REQUEST)
    assert_equal @parent.id, requested.subject_id
    assert_delivery(requested, "申请已受理", "本笔退款申请已受理，请回原单查看进度")
    approve_extra
    send_once
    settle_cash(nil)
    pending = event("extra_refund_succeeded")
    assert_equal "cash", pending.details["issue"]
    assert_equal 1, jobs.size
    settle_cash(1980)
    checked = event("extra_refund_checked")
    Worker.new.perform(pending.id)
    Worker.new.perform(copy(checked, details: checked.details.merge("number" => @parent.order_no)).id)
    assert_empty notices.where(event: SUCCESS)
    message = publish(checked, SUCCESS)
    Worker.new.perform(copy(checked).id)
    notice(receipt("SUCCESS", cash: 1980))
    assert_response :success
    assert_equal 1, notices.where(event: SUCCESS).count
    assert_delivery(message, "退款成功", "本笔退款成功，请回原单查看明细")
    assert_equal 1, @sent
  end

  test "overtime termination, reapplication and direct success stay on the parent" do
    EVENTS.each { |key| switch(key) }
    used_extra
    approve_extra
    send_once
    notice(receipt("CLOSED"))
    assert_response :success
    failed = publish(event("extra_refund_failed"), FAILURE)
    Appointments::OvertimeRefundExecution.follow_up!(@desk, @parent.id, segment: @row.id, version: version,
      refund_no: @number, action: "extra_reapply")
    linked = publish(event("extra_reapplied"), REQUEST)
    @number = @row.reload.overtime_refunds.last.fetch("refund_no")
    @reference = @reference.next
    approve_extra
    send_once
    settle_cash(@amount)
    success = publish(event("extra_refund_succeeded"), SUCCESS)
    assert_equal 3, [ failed, linked, success ].map { |row| node(row) }.uniq.size
    assert_delivery(failed, "终止未退款", "本笔退款已核实终止，未退款，请回原单查看")
    assert_delivery(success, "退款成功", "本笔退款成功，请回原单查看明细")
    assert_empty Notification.where(subject: @row)
  end

  test "an important exhausted cancellation result has one original desk task and an authorized retry reuses its proof" do
    switch(SUCCESS)
    rule(SUCCESS, true)
    rule("retry_minutes", [])
    paid_order
    cancel_order
    approve_cancellation
    send_once
    settle_cash(@amount - 1)
    message = publish(event("refund_succeeded"), SUCCESS)
    @result = 42001
    deliver(message)
    assert_equal "failed", message.reload.status
    assert_equal [ SUCCESS ], tasks.map(&:task_status)
    sign_in @desk
    get admins_tasks_path(desk: "notice", issue: SUCCESS, q: @parent.order_no)
    assert_response :ok
    assert_select "tbody tr", count: 1
    link = css_select("tbody a").sole["href"]
    get link
    assert_response :ok
    assert_select "##{URI(link).fragment}", /本笔退款成功/
    assert_raises(Notifications::Error) { Notifications.retry_failed!(message, ids: [ "template" ], actor: @desk) }
    Notifications.retry_failed!(message.reload, ids: [ "template" ], actor: @admin)
    @result = 0
    deliver(message)
    assert_equal "sent", message.reload.status
    assert_equal 2, @deliveries.size
    assert_equal @deliveries.first, @deliveries.last
    assert_empty tasks
    assert_equal 1, @sent
  end

  test "an ordinary unresolved notification cannot generate a task or a second send for a closed order" do
    switch(FAILURE)
    rule(FAILURE, false)
    paid_order
    cancel_order
    approve_cancellation
    send_once
    notice(receipt("CLOSED"))
    message = publish(event("refund_failed"), FAILURE)
    @result = -1
    2.times { deliver(message) }
    assert_equal 1, @deliveries.size
    assert_empty tasks
    assert_equal "sending", message.reload.status
    assert_raises(Notifications::Error) { Notifications.retry_failed!(message, ids: [ "template" ], actor: @admin) }
  end

  test "automatic retry stops after review and switch changes invalidate the old receipt" do
    switch(REQUEST)
    switch(SUCCESS)
    rule("retry_minutes", [ 1 ])
    paid_order
    cancel_order
    request = publish(event("cancel_confirmed"), REQUEST)
    @result = 42001
    deliver(request)
    assert request.reload.scheduled_at
    approve_cancellation
    travel_to request.scheduled_at + 1.second
    deliver(request)
    assert_predicate request.reload, :disabled?
    send_once
    settle_cash(@amount)
    result = publish(event("refund_succeeded"), SUCCESS)
    switch(SUCCESS, "0")
    switch(SUCCESS)
    deliver(result)
    assert_predicate result.reload, :disabled?
    assert_equal 1, @deliveries.size
  end

  test "a conflicting receipt invalidates delivery without changing the settlement" do
    EVENTS.each { |key| switch(key) }
    completed_service
    review(claim(5000))
    send_once
    settle_cash(4900)
    message = publish(event("refund_succeeded"), SUCCESS)
    Appointments::ServiceRefundReceipt.flag(@row.payment_no, @number, "mismatch")
    deliver(message)
    assert_predicate message.reload, :disabled?
    assert_equal 5000, @row.reload.refunded
    assert_empty @deliveries
  end

  test "the application app cannot substitute for an unconfigured original source" do
    switch(REQUEST)
    paid_order
    @source.with_lock { Appointments::NoticeAccount.new(@source).change!("", @admin) }
    other = @apps.last
    other.with_lock { Appointments::NoticeAccount.new(other).change!(@account.id.to_s, @admin) }
    cancel_order
    log = event("cancel_confirmed")
    assert_equal [ log.id ], jobs
    Worker.new.perform(log.id)
    assert_includes Log.where(action: "notification.order_skipped").sole.details["reason"], "原小程序"
    assert_empty notices
    assert_empty @deliveries
  end

  test "a missing binding cannot use another refund template or backfill after binding" do
    switch(REQUEST)
    Notifications::TemplateMessages.new(@account).unbind!(event: REQUEST, actor: @admin,
      revision: Notifications::AccountConfiguration.new(@account).revision)
    paid_order
    cancel_order
    log = event("cancel_confirmed")
    Worker.new.perform(log.id)
    assert_includes Log.where(action: "notification.order_skipped").sole.details["reason"], "未绑定"
    bind(REQUEST)
    Worker.new.perform(log.id)
    assert_empty notices
    assert_empty @deliveries
  end

  test "new binding and missing follower cannot reassign the original buyer" do
    switch(REQUEST)
    completed_service
    claim(4500)
    first = publish(event("service_refund"), REQUEST)
    bind(REQUEST)
    deliver(first)
    assert_predicate first.reload, :disabled?
    claim(2500)
    second = publish(event("service_refund"), REQUEST)
    @fan.official_account_fan.update!(subscribed: false, unsubscribed_at: Time.current)
    deliver(second)
    assert_predicate second.reload, :disabled?
    assert_empty @deliveries
  end

  private

  def jobs = Worker.jobs.drop(@start).map { |job| job["args"].sole }
  def notices = Notification.where(subject: @parent, event: EVENTS)
  def node(row) = row.payload.dig("target", "order_notice", "node")
  def tasks = Admins::BuyerNoticeTasks.new(Admins::UserAccess.new(@desk)).rows(order_id: @parent.id)

  def bind(key)
    Rails.cache.write(direct_token_key(@account), @account.appid)
    Notifications::TemplateMessages.new(@account).bind!(event: key, template_id: "refund", actor: @admin,
      revision: Notifications::AccountConfiguration.new(@account).revision,
      mapping: { thing1: "tip", time2: "occurred_at", phrase3: "status" })
  end

  def switch(key, value = "1")
    name = Directory::Change::NOTICE_EVENTS.key(key)
    record = Setting.find_or_initialize_by(key: "notifications")
    Directory::Change.new(actor: @admin, revision: Directory::Change.revision(name, record, nil)).setting(name, value)
  end

  def rule(key, value)
    rules = Directory::BuyerNoticeRules
    token = rules.read(actor: @admin).fetch(key).token
    rules.publish!(actor: @admin, edits: { key => { token: token, value: value } })
  end

  def publish(log, key)
    assert_equal 1, jobs.count(log.id), "committed #{log.action} should enqueue exactly once"
    2.times { Worker.new.perform(log.id) }
    message = notices.where(event: key).where("payload #>> '{target,order_notice,event_id}' = ?", log.id.to_s).sole
    assert_equal resolve(log).node, node(message)
    assert_equal @fan.id, message.payload.dig("target", "user_app_id")
    assert_equal @account.id, message.payload.dig("target", "app_id")
    message
  end

  def deliver(message)
    Rails.cache.write(direct_token_key(@account), @account.appid)
    Notifications::Delivery.run(message.id)
  end

  def assert_delivery(message, status, tip)
    assert_difference(-> { @deliveries.size }, 1) { 2.times { deliver(message) } }
    assert_equal "sent", message.reload.status, message.error_message
    data = @deliveries.last
    assert_equal @fan.openid, data.fetch("touser")
    assert_equal status, data.dig("data", "phrase3", "value")
    assert_equal tip, data.dig("data", "thing1", "value")
    assert data.dig("data", "time2", "value").present?
    [ @patient.name, @patient.phone, @patient.id_number, @worker.nickname, @values[:contact][:phone],
      @row.payment_no, *@row.reload.refund_items.pluck("refund_no") ].each do |value|
      refute_includes [ data, message.payload ].to_json, value
    end
  end
end
