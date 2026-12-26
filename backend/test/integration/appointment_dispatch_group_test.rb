require "test_helper"
require "sidekiq/testing"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_worker"
require_relative "../support/wechat_http_test"

class AppointmentDispatchGroupTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentWorker
  include Devise::Test::IntegrationHelpers
  include WechatHttpTest

  EVENT = Appointments::DispatchGroup::EVENT
  NOTICE = Appointments::DispatchGroupNotice
  FLOW = Appointments::Dispatch
  KEY = "fake-dispatch-group-a"
  OTHER = "fake-dispatch-group-b"

  setup do
    travel_to Time.zone.local(2026, 12, 23, 9)
    install_wechat_stubs
    @sent = []
    @stubs.post("/cgi-bin/webhook/send") do |env|
      @sent << [ env.params["key"], JSON.parse(env.body).dig("text", "content") ]
      raise Faraday::TimeoutError if @unknown
      response_for(errcode: @rejected ? 93000 : 0, errmsg: "must not log #{KEY}")
    end
    prepare_appointments
    @desk = create_authorized_admin!(username: "group_dispatcher", role: "customer_service")
    @admin = create_authorized_admin!(username: "group_manager")
    sign_in @admin
  end
  teardown { remove_wechat_stubs }

  test "only one safe tail is published on the real timeout, never while reading or replaying" do
    configure
    order = invite
    attempt = order.assignment.fetch("attempt_no")
    travel_to(order.invitation_due - 1.second)
    FLOW.expire!(order.id, attempt)
    assert_empty notices
    travel_to(order.invitation_due)
    assert_equal 1, pending(order)
    assert_empty notices
    2.times { AppointmentDispatchWorker.new.perform(order.id, attempt) }
    event = Log.where(action: EVENT, target_type: "Order", target_id: order.id).sole
    row = notices.sole
    assert_equal row, NOTICE.publish(order.reload, event)
    assert_equal 1, notices.count
    assert_equal event.id, row.payload.dig("target", "context", "event_id")
    assert_equal "pending", row.status
    assert_equal 1, pending(order)
    assert_empty @sent
    before = order.attributes
    2.times { Notifications::Delivery.run(row.id) }
    assert_equal "sent", row.reload.status
    assert_equal [ [ KEY, NOTICE::TEXT.sub("{order_tail}", order.order_no.last(4)) ] ], @sent
    [ order.order_no, @patient.phone, @patient.name, @taker.name, @hospital.name, attempt, KEY ].each do |sensitive|
      refute_includes row.attributes.to_json, sensitive
    end
    refute_includes Log.where(category: %w[wechat notification]).pluck(:details).to_json, KEY
    assert_equal before, order.reload.attributes
    assert_equal 1, pending(order)
  end

  test "only the current round can send and manual withdrawal is not a timeout" do
    configure
    order = invite
    FLOW.withdraw!(@desk, order.id, version: order.lock_version, attempt: order.assignment.fetch("attempt_no"), reason: "verify")
    assert_empty notices
    first = expire(invite(order.reload))
    attempt = order.assignment.fetch("attempt_no")
    invite(order)
    FLOW.expire!(order.id, attempt)
    assert_equal 0, pending(order)
    assert_skipped(first)
    second = expire(order)
    refute_equal first.idempotency_key, second.idempotency_key
    Notifications::Delivery.run(second.id)
    assert_equal "sent", second.reload.status
    assert_equal 1, @sent.size
    assert_equal 2, notices.count
  end

  test "no configured or confirmed group, overdue configuration and old events do not generate messages" do
    create_template
    # Unreadable credentials cannot fall through to a deployment setting.
    Setting.create!(key: "wechat_notifications", settings: { "webhook_key" => { "ciphertext" => "invalid" } })
    patch enable_admins_group_notice_path(@template), params: { confirmation: confirmation }
    refute @template.reload.enabled?
    group(KEY)
    patch enable_admins_group_notice_path(@template)
    refute @template.reload.enabled?
    order = invite
    travel_to(order.invitation_due + 1.minute)
    switch(true)
    FLOW.expire!(order.id, order.assignment.fetch("attempt_no"))
    assert_empty notices
    assert_equal 1, pending(order)
    switch(false)
    expire(invite(order.reload))
    switch(true)
    NOTICE.publish(order, Log.where(action: EVENT, target_type: "Order", target_id: order.id).order(:id).last)
    assert_empty notices
    assert_empty @sent
  end

  test "only the system administrator can enable the confirmed group, preview and inspect a receipt" do
    group(KEY)
    create_template
    old = confirmation
    group(OTHER)
    patch enable_admins_group_notice_path(@template), params: { confirmation: old }
    refute @template.reload.enabled?
    fresh = confirmation
    [ @desk, create_authorized_admin!(username: "group_ops", role: "operator") ].each do |actor|
      sign_in actor
      get admins_group_notices_path
      assert_response :forbidden
      post preview_admins_group_notices_path(event: EVENT), params: body, as: :json
      assert_response :forbidden
      patch enable_admins_group_notice_path(@template), params: { confirmation: fresh }
      assert_response :forbidden
      get admins_notifications_path
      assert_response :forbidden
    end
    sign_in @admin
    switch(true)
    row = expire(invite)
    access = Setting.find_by!(key: "admin_user_access:#{@admin.id}")
    access.update!(settings: access.settings.merge("app_ids" => [ @apps.last.id ]))
    get admins_notification_path(row)
    assert_response :forbidden
    assert_skipped(row)
    assert_empty @sent
  end

  test "switching groups even away and back invalidates confirmation, same robot rotation preserves identity" do
    configure
    order = invite
    row = expire(order)
    group("fake-rotated-key", same: true)
    Notifications::Delivery.run(row.id)
    assert_equal "sent", row.reload.status
    assert_equal "fake-rotated-key", @sent.sole.first
    second = expire(invite(order))
    group(OTHER)
    group("fake-rotated-key")
    get admins_group_notices_path(event: EVENT)
    assert_select "td.marketing-status", /已暂停/
    assert_skipped(second)
    expire(invite(order))
    assert_equal 2, notices.count
    assert_equal 1, @sent.size
  end

  test "editing a template, changing the active template or disabling then reopening leaves old snapshots inert" do
    configure
    order = invite
    row = expire(order)
    patch admins_group_notice_path(@template), params: { notification_content: body[:notification_content].merge(
      name: "改名", revision: @template.revision) }, as: :json
    assert_response :success
    assert_skipped(row)
    second = expire(invite(order))
    switch(false)
    switch(true)
    assert_skipped(second)
    third = expire(invite(order))
    create_template("备用提醒")
    switch(true)
    assert_skipped(third)
    assert_empty @sent
  end

  test "invalid text, extra variables and additional messages cannot be previewed or saved" do
    [ NOTICE::TEXT + @patient.phone, NOTICE::TEXT + "{name}", NOTICE::TEXT.sub("{order_tail}", "{order_ tail}"),
      NOTICE::TEXT + @patient.name, NOTICE::TEXT + @hospital.name ].each do |text|
      post preview_admins_group_notices_path(event: EVENT), params: body(text), as: :json
      assert_response :unprocessable_content
      refute_includes response.body, text
      post admins_group_notices_path(event: EVENT), params: body(text), as: :json
      assert_response :unprocessable_content
    end
    params = body
    params[:notification_content][:messages] *= 2
    post admins_group_notices_path(event: EVENT), params: params, as: :json
    assert_response :unprocessable_content
    assert_empty GroupNoticeTemplate.where(event: EVENT)
    refute_includes Log.where(category: "notification").pluck(:details).to_json, @patient.phone
  end

  test "a failed reminder never changes the task and an old retry cannot resend a second failure" do
    configure
    order = invite
    row = expire(order)
    before = order.attributes
    @rejected = true
    Notifications::Delivery.run(row.id)
    assert_equal "failed", row.reload.status
    assert_equal 1, pending(order)
    refute_includes row.response_data.to_json, KEY
    get admins_notification_path(row)
    assert_select "input[name=notice_attempt][value='1']"
    retry_params = { notice_attempt: 1, message_ids: row.retryable_ids }
    post retry_failed_admins_notification_path(row), params: retry_params
    assert_equal "pending", row.reload.status
    Notifications::Delivery.run(row.id)
    assert_equal 2, row.reload.attempt_count
    post retry_failed_admins_notification_path(row), params: retry_params
    assert_equal "failed", row.reload.status
    assert_equal order.reload.attributes, before
    assert_equal 2, @sent.size
    invite(order)
    get admins_notification_path(row)
    assert_select "input[name=notice_attempt]", count: 0
    post retry_failed_admins_notification_path(row), params: retry_params.merge(notice_attempt: 2)
    assert_equal "failed", row.reload.status
    assert_equal 0, pending(order)
  end

  test "loss of the retry operator's grant after enqueue prevents a second call" do
    configure
    row = expire(invite)
    @rejected = true
    Notifications::Delivery.run(row.id)
    assert_equal "failed", row.reload.status
    other = create_authorized_admin!(username: "backup_group_manager")
    sign_in other
    post retry_failed_admins_notification_path(row), params: { notice_attempt: row.attempt_count, message_ids: row.retryable_ids }
    assert_equal "pending", row.reload.status
    Setting.find_by!(key: "admin_user_access:#{other.id}").update!(settings: {})
    @rejected = false
    assert_skipped(row)
    assert_equal 1, @sent.size
  end

  test "a timeout at the provider is uncertain and never creates a second call or a second task" do
    configure
    order = invite
    row = expire(order)
    @unknown = true
    2.times { Notifications::Delivery.run(row.id) }
    assert_equal "unknown", row.reload.delivery_outcome
    assert_empty row.retryable_ids
    assert_equal 1, @sent.size
    assert_equal 1, pending(order)
  end

  test "a failed enable audit cannot leave an active switch or confirmation" do
    group(KEY)
    create_template
    token = confirmation
    deny = ->(log) { raise ActiveRecord::RecordNotSaved if log.action == "notification.group_enable" && log.status == "success" }
    Log.set_callback(:create, :before, deny)
    begin
      patch enable_admins_group_notice_path(@template), params: { confirmation: token }
    ensure
      Log.skip_callback(:create, :before, deny)
    end
    refute @template.reload.enabled?
    assert_nil Appointments::DispatchGroup.new.approval
    assert_empty notices
  end

  test "an accepted invitation, a mismatched deadline and a timed out round without trusted invitation evidence never reach the group" do
    configure
    order = invite
    round = order.assignment
    details = order.details.deep_dup
    details["assignment"]["attempt_no"] = BusinessNumber.generate
    order.update!(details: details)
    expire(order)
    assert_empty notices
    invite(order)
    details = order.details.deep_dup
    details["assignment"]["accept_minutes"] = round["accept_minutes"] + 1
    order.update!(details: details)
    expire(order)
    assert_empty notices
    invite(order)
    attempt = order.assignment.fetch("attempt_no")
    deadline = order.invitation_due
    session = appointment_session(@apps.first, @worker)
    as_worker { FLOW.respond!(session, id: order.id, attempt: attempt, version: order.lock_version, answer: :accept) }
    travel_to(deadline)
    FLOW.expire!(order.id, attempt)
    assert_equal "accepted", order.reload.assignment["status"]
    assert_empty notices
    assert_empty @sent
  end

  test "a forged snapshot and an enabled flag without confirmation do not authorize a send" do
    create_template
    group(KEY)
    @template.change_enabled!(true)
    order = invite
    expire(order)
    assert_empty notices
    switch(false)
    switch(true)
    row = expire(invite(order))
    fake = Notification.create!(event: EVENT, subject: order, status: "pending", idempotency_key: SecureRandom.hex,
      payload: row.payload.deep_merge("messages" => [ { "id" => "msg_1", "type" => "text", "content" => { "text" => order.order_no } } ]))
    assert_skipped(fake)
    assert_empty @sent
  end

  test "timeout rollback removes the notification, registration failure preserves the original task" do
    configure
    order = invite
    Order.transaction(requires_new: true) do
      expire(order)
      assert_equal 1, notices.count
      raise ActiveRecord::Rollback
    end
    assert_empty notices
    assert_empty Log.where(action: EVENT, target_type: "Order", target_id: order.id)
    failure = ->(row) { raise "simulated registration failure" if row.event == EVENT }
    Notification.set_callback(:create, :before, failure)
    begin
      expire(order.reload)
    ensure
      Notification.skip_callback(:create, :before, failure)
    end
    assert_equal "timeout", order.assignment["reason"]
    assert_equal 1, pending(order)
    assert_empty notices
    assert_equal 1, Log.where(action: "notification.group_skipped", target_type: "Order", target_id: order.id).count
    assert_empty @sent
  end

  private

  def notices = Notification.where(event: EVENT)

  def pending(order)
    Admins::FulfillmentTasks.orders(Order.appointments.where(id: order.id), Time.current)
      .where("work.issue = 'timeout'").count(:all)
  end

  def body(text = NOTICE::TEXT)
    { notification_content: { name: "派单超时提醒", messages: [ { type: "text", content: { text: text } } ] } }
  end

  def create_template(name = "派单超时提醒")
    post admins_group_notices_path(event: EVENT), params: { notification_content: body[:notification_content].merge(name: name) }, as: :json
    assert_response :success
    @template = GroupNoticeTemplate.find_by!(event: EVENT, name: name)
  end

  def confirmation
    get admins_group_notices_path(event: EVENT)
    assert_response :success
    css_select("#status_group_notice_template_#{@template.id} input[name=confirmation]").sole["value"]
  end

  def switch(value)
    path = value ? enable_admins_group_notice_path(@template, event: EVENT) : disable_admins_group_notice_path(@template, event: EVENT)
    patch path, params: { confirmation: confirmation }
    assert_redirected_to admins_group_notices_path(event: EVENT)
    assert_equal value, @template.reload.enabled?
  end

  def group(key, same: false)
    settings = Notifications::WecomSettings.new
    assert settings.save({ webhook_key: key, revision: settings.revision, same_robot: same ? "1" : "0" }, actor: @admin, request: nil)
  end

  def configure
    group(KEY)
    create_template
    switch(true)
  end

  def invite(order = nil)
    unless order
      intake = Appointments::Intake.new(@b)
      args = { key: "dispatch-demo", values: @values }
      ticket = intake.preview(**args, choice: "coupon", coupon_id: voucher(@service.price).id).ticket
      order = Appointments::Payment.new(@a).cover!(intake.record!(**args, ticket: ticket).id, ticket: ticket)
    end
    choice = FLOW.candidates(@desk, order.id, version: order.lock_version).sole
    FLOW.invite!(@desk, order.id, version: order.lock_version, ticket: choice.ticket)
    order.reload
  end

  def expire(order)
    travel_to(order.invitation_due)
    FLOW.expire!(order.id, order.assignment.fetch("attempt_no"))
    order.reload
    notices.order(:id).last
  end

  def assert_skipped(row)
    Notifications::Delivery.run(row.id)
    assert_equal "skipped", row.reload.delivery_outcome
    assert_empty row.retryable_ids
  end
end
