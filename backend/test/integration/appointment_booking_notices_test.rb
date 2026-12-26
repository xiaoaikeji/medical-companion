require "test_helper"
require "sidekiq/testing"
require_relative "../support/appointment_setup"
require_relative "../support/appointment_benefits"
require_relative "../support/appointment_arrival"
require_relative "../support/wechat_http_test"

class AppointmentBookingNoticesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentArrival
  include WechatHttpTest

  Proposal = Appointments::CoordinationNotice
  Flow = Appointments::Coordination
  Reminder = Appointments::BookingReminder

  setup do
    travel_to Time.current.change(hour: 15)
    install_wechat_stubs
    prepare_appointments
    @settings.update!(settings: @settings.settings.merge("reply_minutes" => 45))
    @admin = create_authorized_admin!(username: "booking_notices")
    @operator = create_authorized_admin!(username: "timing_ops", role: "operator")
    @staff = create_authorized_admin!(username: "timing_desk", role: "customer_service")
    @sender = App.create!(provider: "wechat", app_type: "official_account", appid: "wxSchedule", nickname: "测试服务")
    all = @apps + [ @sender ]
    confirm_platform!(*all, operator: @admin)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ all.map(&:appid) ] })
    all.each do |app|
      configure_account(app)
      app.update!(verified_digest: AppConfiguration.new(app).digest(app.appsecret))
    end
    @rules = Setting.create!(key: "notifications", settings: {})
    @buyer.user_apps.update_all(unionid: "buyer")
    @fan = UserApp.create!(app: @sender, user: @buyer, openid: "buyer-fan", unionid: "buyer")
    @fan.create_official_account_fan!(subscribed: true, observed_at: Time.current)
    @apps.first.with_lock { Appointments::NoticeAccount.new(@apps.first).change!(@sender.id.to_s, @admin) }
    @sent = []
    @stubs.get("/cgi-bin/template/get_all_private_template") do
      response_for(template_list: [ { template_id: "slot", title: "预约进度", content: "提示：{{thing1.DATA}}" } ])
    end
    @stubs.get("/cgi-bin/user/info") do |env|
      @lookup&.call
      response_for(openid: env.params["openid"], subscribe: 1, unionid: "buyer")
    end
    @stubs.post("/cgi-bin/message/template/send") do |env|
      @sent << JSON.parse(env.body)
      response_for(errcode: @result || 0, msgid: @sent.size)
    end
  end

  teardown { remove_wechat_stubs }

  test "the original timing form changes only this schedule and blocks stale or unauthorized edits" do
    sign_in @operator
    get admins_booking_settings_path
    assert_response :ok
    assert_select "#booking_settings_booking_leads[value=?]", "1440，60"
    tokens = %w[default_area_id hospital_enabled booking_leads].to_h do |field|
      [ field, css_select("input[name='setting_token[#{field}]']").sole["value"] ]
    end
    values = { default_area_id: "", hospital_enabled: "1", booking_leads: "30，120" }
    change_rule(Reminder::SWITCH, "1")
    patch admins_booking_settings_path, params: { booking_settings: values, setting_token: tokens }
    assert_redirected_to admins_booking_settings_path
    assert_equal [ 120, 30 ], Reminder.leads
    assert_equal true, @rules.reload.settings.dig("events", Reminder::EVENT, "enabled")
    log = Log.find_by!(action: "directory.booking_leads")
    assert_equal "提前 1440、60 分钟", OperationLogDetails.for(log).rows["变更前"]
    assert_equal "提前 120、30 分钟", OperationLogDetails.for(log).rows["变更后"]
    values[:booking_leads] = "90"
    patch admins_booking_settings_path, params: { booking_settings: values, setting_token: tokens }
    assert_response :unprocessable_content
    sign_in @staff
    get admins_booking_settings_path
    assert_select "#booking_settings_booking_leads", count: 0
    assert_includes response.body, "提前 120、30 分钟"
    patch admins_booking_settings_path, params: { booking_settings: values, setting_token: tokens }
    assert_response :forbidden
    assert_equal [ 120, 30 ], Reminder.leads
    assert_empty Notification.all
  end

  test "legacy scalar reminder settings never appear as published defaults" do
    sign_in @operator
    [ false, nil, "off" ].each do |entry|
      @rules.update!(settings: { events: { Reminder::EVENT => entry } })
      assert_nil Reminder.leads
      original = @rules.settings
      get admins_booking_settings_path
      assert_response :ok
      assert_select "#booking_settings_booking_leads[placeholder=?]", "原设置待核实"
      assert_raises(Directory::Change::Conflict) { set_leads("120") }
      assert_equal original, @rules.reload.settings
    end
    assert_empty Notification.all
  end

  test "invalid or unverified offsets never schedule an old arrangement or imply an opening" do
    [ "0", "-1", "60,60", "", "1.2", "90, " ].each do |input|
      assert_raises(Directory::Change::Conflict) { set_leads(input) }
    end
    @rules.update!(settings: { events: { Reminder::EVENT => { lead_minutes: [ 30 ] } } })
    assert_nil Reminder.leads
    change_rule(Reminder::SWITCH, "1")
    arrival_setup
    order = booked
    old = Log.find_by!(action: "appointment.ready", target_id: order.id)
    assert_nil old.details["booking_reminder"]
    set_leads("30")
    assert_equal [ 30 ], Reminder.leads
    travel_to @at - 30.minutes
    assert_no_difference([ "Notification.count", "Log.count" ]) { AppointmentReminderWorker.new.perform(old.id, 30) }
  end

  test "failed offset audit rolls back and keeps unrelated switches" do
    change_rule(Reminder::SWITCH, "1")
    previous = @rules.reload.settings
    fail_log = ->(entry) { raise "audit" if entry.action == "directory.booking_leads" }
    begin
      Log.set_callback(:create, :before, fail_log)
      assert_raises(RuntimeError) { set_leads("10") }
    ensure
      Log.skip_callback(:create, :before, fail_log)
    end
    assert_equal previous, @rules.reload.settings
    assert_equal [ 1440, 60 ], Reminder.leads
  end

  test "the actual proposal produces one reminder without starting the reply window" do
    enable(Proposal::EVENT)
    row = unpaid
    log = propose(row)
    2.times { AppointmentNoticeWorker.new.perform(log.id) }
    message = Notification.where(subject: row, event: Proposal::EVENT).sole
    2.times { deliver(message) }
    assert_equal "sent", message.status
    assert_equal @fan.openid, @sent.sole["touser"]
    refute_match(/王明华|郑小秋|130000|小林|青松医院/, @sent.inspect)
    assert_equal "proposed", row.reload.coordination["state"]
    assert_nil Flow.deadline(row)
    travel 5.minutes
    offer = Flow.receive!(@b, row.id, version: row.lock_version)
    assert_in_delta 45.minutes, offer.reply_due_at - Time.current, 1
    assert_equal 1, @sent.size
  end

  test "only the new proposal remains eligible and a verified read removes its important issue" do
    enable(Proposal::EVENT, important: true)
    row = unpaid
    first = propose(row)
    AppointmentNoticeWorker.new.perform(first.id)
    old = Notification.where(subject: row, event: Proposal::EVENT).sole
    replacement = propose(row, @at + 1.hour)
    deliver(old)
    assert_predicate old, :disabled?
    AppointmentNoticeWorker.new.perform(replacement.id)
    fresh = Notification.where(subject: row, event: Proposal::EVENT).where.not(id: old.id).sole
    @result = -1
    deliver(fresh)
    assert_equal 1, @sent.size
    tasks = Admins::SharedTasks.new(Admins::UserAccess.new(@staff))
    assert_equal 1, tasks.list(desk: "notice", issue: Proposal::EVENT).count
    assert_nil Flow.deadline(row.reload)
    Flow.receive!(@b, row.id, version: row.lock_version)
    assert_equal 0, tasks.list(desk: "notice", issue: Proposal::EVENT).count
    assert_equal 1, @sent.size
  end

  test "a user opening an offer during channel checks prevents sending it" do
    enable(Proposal::EVENT)
    row = unpaid
    AppointmentNoticeWorker.new.perform(propose(row).id)
    message = Notification.where(subject: row, event: Proposal::EVENT).sole
    @lookup = -> { Flow.receive!(@b, row.id, version: row.reload.lock_version) }
    deliver(message)
    assert_predicate message, :disabled?
    assert_empty @sent
    assert Flow.deadline(row.reload)
  end

  test "confirmed nodes are independent of later offset edits and recheck the original account" do
    enable(Reminder::EVENT)
    set_leads("120，60")
    arrival_setup
    row = booked
    source = Log.where(action: "appointment.ready", target_id: row.id).sole
    assert_equal [ 120, 60 ], source.details.dig("booking_reminder", "minutes")
    travel_to @at - 2.hours
    2.times { AppointmentReminderWorker.new.perform(source.id, 120) }
    item = Notification.where(subject: row, event: Reminder::EVENT).sole
    set_leads("30")
    deliver(item)
    assert_equal "sent", item.status
    travel_to @at - 1.hour
    AppointmentReminderWorker.new.perform(source.id, 60)
    second = Notification.where(subject: row, event: Reminder::EVENT).where.not(id: item.id).sole
    @fan.official_account_fan.update!(subscribed: false)
    deliver(second)
    assert_predicate second, :disabled?
    assert_equal 1, @sent.size
    assert_equal "scheduled", row.reload.status
  end

  test "same person rescheduling invalidates a queued node and schedules the new arrangement" do
    enable(Reminder::EVENT)
    arrival_setup
    row = booked
    source = Log.where(action: "appointment.ready", target_id: row.id).sole
    travel_to @at - 1.hour
    AppointmentReminderWorker.new.perform(source.id, 60)
    old = Notification.where(subject: row, event: Reminder::EVENT).sole
    changed = @at + 1.day
    flow = Appointments::Change
    flow.request!(@b, row.id, version: row.lock_version, kind: "reschedule", at: changed)
    choice = flow.options(@desk, row.id, version: row.reload.lock_version, at: changed).sole
    flow.propose!(@desk, row.id, version: row.lock_version, ticket: choice.ticket)
    offer = flow.receive!(@a, row.id, version: row.reload.lock_version)
    flow.respond!(@b, row.id, version: offer[:version], decision: :agree)
    deliver(old)
    assert_predicate old, :disabled?
    fresh = Log.where(action: "appointment.change_applied", target_id: row.id).sole
    assert_equal [ 1440, 60 ], fresh.details.dig("booking_reminder", "minutes")
    travel_to changed - 1.day
    2.times { AppointmentReminderWorker.new.perform(fresh.id, 1440) }
    item = Notification.where(subject: row, event: Reminder::EVENT).where.not(id: old.id).sole
    deliver(item)
    assert_equal "sent", item.status
    assert_equal 1, @sent.size
  end

  test "only future nodes are scheduled on commit and never on rollback" do
    enable(Reminder::EVENT)
    arrival_setup
    worker = AppointmentReminderWorker
    source_jobs = worker.jobs.size
    Order.transaction(requires_new: true) do
      booked(key: "rolled-back")
      assert_equal source_jobs, worker.jobs.size
      raise ActiveRecord::Rollback
    end
    assert_equal source_jobs, worker.jobs.size
    row = booked(key: "new-order", at: @at + 1.day)
    original = Log.find_by!(action: "appointment.ready", target_id: row.id)
    assert_equal [ [ original.id, 1440 ], [ original.id, 60 ] ], worker.jobs.drop(source_jobs).pluck("args")
    flow = Appointments::Change
    flow.request!(@b, row.id, version: row.lock_version, kind: "reschedule", at: @at)
    choice = flow.options(@desk, row.id, version: row.reload.lock_version, at: @at).sole
    flow.propose!(@desk, row.id, version: row.lock_version, ticket: choice.ticket)
    offer = flow.receive!(@a, row.id, version: row.reload.lock_version)
    flow.respond!(@b, row.id, version: offer[:version], decision: :agree)
    replacement = Log.find_by!(action: "appointment.change_applied", target_id: row.id)
    assert_equal [ 60 ], replacement.details.dig("booking_reminder", "minutes")
    assert_equal [ [ replacement.id, 60 ] ], worker.jobs.drop(source_jobs + 2).pluck("args")
    travel_to @at - 1.hour
    worker.new.perform(original.id, 1440)
    worker.new.perform(replacement.id, 60)
    assert_equal 1, Notification.where(subject: row, event: Reminder::EVENT).count
  end

  test "a delayed timer cannot pile an older reminder on top of a later one" do
    enable(Reminder::EVENT)
    set_leads("120,60")
    arrival_setup
    row = booked
    source = Log.find_by!(action: "appointment.ready", target_id: row.id)
    travel_to @at - 1.hour
    [ 120, 60, 120, 60 ].each { |lead| AppointmentReminderWorker.new.perform(source.id, lead) }
    message = Notification.where(subject: row, event: Reminder::EVENT).sole
    assert_equal 60, Log.find(message.payload.dig("target", "order_notice", "event_id")).details["lead_minutes"]
    deliver(message)
    assert_equal 1, @sent.size
  end

  test "an older queued reminder stops before delivery and a later node has its own receipt" do
    order, source, older = first_reminder
    travel_to @at - 1.hour
    2.times { deliver(older) }
    assert_predicate older, :disabled?
    assert_empty @sent
    AppointmentReminderWorker.new.perform(source.id, 60)
    later = Notification.where(subject: order, event: Reminder::EVENT).where.not(id: older.id).sole
    deliver(later)
    assert_equal "sent", later.status
    assert_equal 1, @sent.size
  end

  test "manual resend crossing the next node during preflight retains the exhausted issue" do
    order, source, older = first_reminder(important: true)
    @result = 42001
    deliver(older)
    failed = older.results
    assert_equal "exhausted", failed.sole["buyer_state"]
    Notifications.retry_failed!(older, ids: [ "template" ], actor: @admin)
    @lookup = -> { travel_to @at - 1.hour }
    @result = 0
    deliver(older)
    @lookup = nil
    assert_equal failed, older.results
    assert_equal 1, @sent.size
    assert_raises(Notifications::Error) { Notifications.retry_failed!(older, ids: [ "template" ], actor: @admin) }
    assert_equal "failed", older.reload.status
    tasks = Admins::SharedTasks.new(Admins::UserAccess.new(@staff))
    assert_equal 1, tasks.list(desk: "notice", issue: Reminder::EVENT).count
    AppointmentReminderWorker.new.perform(source.id, 60)
    later = Notification.where(subject: order, event: Reminder::EVENT).where.not(id: older.id).sole
    @result = -1
    2.times { deliver(later) }
    assert_predicate later, :uncertain?
    assert_empty later.retryable_ids
    assert_equal 2, @sent.size
    entries = tasks.list(desk: "notice", issue: Reminder::EVENT).to_a
    assert_equal %w[notice_exhausted notice_unknown], entries.map(&:task_progress).sort
    assert_equal 2, entries.map(&:task_section).uniq.size
    travel_to @at
    assert_equal 0, tasks.list(desk: "notice", issue: Reminder::EVENT).count
  end

  test "losing resend permission never consumes an earlier reminder or authorizes the later one" do
    _, _, older = first_reminder(important: true)
    @result = 40014
    deliver(older)
    original = older.results
    other = create_authorized_admin!(username: "booking_retry")
    Notifications.retry_failed!(older, ids: [ "template" ], actor: other)
    Setting.find_by!(key: "admin_user_access:#{other.id}").destroy!
    deliver(older)
    assert_equal original, older.results
    assert_equal 1, @sent.size
    assert_equal 1, Admins::SharedTasks.new(Admins::UserAccess.new(@staff)).list(desk: "notice", issue: Reminder::EVENT).count
  end

  private

  def first_reminder(important: false)
    enable(Reminder::EVENT, important: important)
    if important
      rules = Directory::BuyerNoticeRules
      token = rules.read(actor: @operator).fetch("retry_minutes").token
      rules.publish!(actor: @operator, edits: { "retry_minutes" => { token: token, value: [] } })
    end
    set_leads("120,60")
    arrival_setup
    order = booked
    source = Log.find_by!(action: "appointment.ready", target_id: order.id)
    travel_to @at - 2.hours
    AppointmentReminderWorker.new.perform(source.id, 120)
    [ order, source, Notification.where(subject: order, event: Reminder::EVENT).sole ]
  end

  def unpaid = record(@a, "unpaid", at: @at + 4.hours, accept_coordination: true)

  def propose(row, at = @at)
    ticket = Flow.options(@staff, row.id, version: row.reload.lock_version, at: at).first.ticket
    Flow.propose!(@staff, row.id, version: row.lock_version, ticket: ticket)
    Log.where(action: Proposal::EVENT, target_id: row.id).order(:id).last
  end

  def enable(event, important: false)
    revision = Notifications::AccountConfiguration.new(@sender).revision
    Notifications::TemplateMessages.new(@sender).bind!(event: event, template_id: "slot", mapping: { thing1: "tip" },
      revision: revision, actor: @admin)
    change_rule(Directory::Change::NOTICE_EVENTS.key(event), "1")
    return unless important
    rules = Directory::BuyerNoticeRules
    token = rules.read(actor: @operator).fetch(event).token
    rules.publish!(actor: @operator, edits: { event => { token: token, value: true } })
  end

  def change_rule(key, value)
    revision = Directory::Change.revision(key, @rules.reload, @settings)
    Directory::Change.new(actor: @operator, revision: revision).setting(key, value)
  end

  def set_leads(value) = change_rule(Reminder::LEADS, value)

  def deliver(message)
    Rails.cache.write(direct_token_key(@sender), @sender.appid)
    Notifications::Delivery.run(message.id)
    message.reload
  end
end
