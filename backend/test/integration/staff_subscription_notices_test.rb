require "test_helper"
require "sidekiq/testing"
require_relative "../support/mini_program_staff_orders"
require_relative "../support/wechat_http_test"

class StaffSubscriptionNoticesTest < ActionDispatch::IntegrationTest
  include MiniProgramStaffOrders
  include WechatHttpTest

  Subscriptions = Notifications::StaffSubscriptions
  Settings = Subscriptions::Settings
  Unavailable = Subscriptions::Unavailable
  Notice = Appointments::InvitationNotice
  INVITED = "appointment.invited"
  REMINDER = Notice::REMINDER
  CONTACT = Appointments::ContactChange::EVENT

  # These are internal contracts, not examples of a WeChat request or receipt.
  class LocalChannel
    attr_accessor :decision, :check
    attr_reader :sent, :templates, :verified

    def initialize
      @sent, @templates, @verified, @decision = [], {}, {}, :accepted
    end

    def verify(envelope) = @verified[envelope]

    def template(app, id)
      @check&.call
      @templates[[ app.id, id ]]
    end

    def deliver(identity, data)
      @sent << [ identity.user_id, identity.id, identity.appid, identity.openid, data ]
      raise IOError, "internal only" if @decision == :interrupted
      @decision
    end
  end

  setup do
    install_wechat_stubs
    prepare_staff
    @manager = create_authorized_admin!(username: "staff_delivery")
    confirm_platform!(*@apps, operator: @manager)
    @group = Setting.create!(key: "wechat", settings: { unionid_app_groups: [ @apps.map(&:appid) ] })
    @apps.each do |app|
      configure_account(app)
      app.update!(verified_digest: AppConfiguration.new(app).digest(app.appsecret))
    end
    @binding.update!(unionid: "staff-union")
    @alternative = UserApp.create!(app: @apps.first, user: @worker, openid: "staff-first", unionid: @binding.unionid)
    @channel = LocalChannel.new
    @original = Subscriptions.method(:channel)
    select_channel(@channel)
  end

  teardown do
    Subscriptions.define_singleton_method(:channel, @original) if @original
    remove_wechat_stubs
  end

  test "absent or unverified permissions never borrow the buyer or hide work from either entry" do
    select_channel(nil)
    assert_raises(Unavailable) { Subscriptions.receive!(accept: true) }
    assert_raises(Unavailable) { bind }
    select_channel(@channel)
    enable
    assert_raises(Unavailable) { Subscriptions.receive!(accept: true) }
    UserApp.for_app(@apps.first).find_by!(user: @buyer).update!(unionid: "buyer-union")
    staff_booking
    2.times { assert_equal :pending, publish }
    assert_equal 1, Log.where(action: "notification.staff_skipped").count
    assert_empty Notification.where(event: INVITED)
    assert_equal @row.order_no, staff_request(invitation).fetch("number")
    other_headers = switch(token_for(@alternative), app: @apps.first)
    assert_equal @row.order_no, staff_request(invitation, app: @apps.first, headers: other_headers).fetch("number")
    assert_empty @channel.sent
  end

  test "a long permission at another entry beats a one-off on the current device without a second send" do
    once = enable
    grant(@binding, once)
    long = bind(@alternative, "long")
    grant(@alternative, long, "long")
    staff_booking
    row = publish
    assert_equal @alternative.id, row.payload.dig("target", "user_app_id")
    assert_equal 1, remaining(@binding, once)
    assert_equal row.id, publish.id
    assert_equal 1, Notification.where(event: INVITED).count
    @binding.update!(sessions: {})
    deliver(row)
    assert_equal "sent", row.status
    assert_equal [ @worker.id, @alternative.id, @alternative.appid, @alternative.openid ], @channel.sent.sole.take(4)
    assert_equal long, @channel.sent.sole.last.fetch("template_id")
    assert_equal @row.invitation_due.iso8601, @channel.sent.sole.last.dig("data", "time2")
    assert_equal true, ledger(@alternative, long)["active"]
    assert_equal 1, remaining(@binding, once)
    assert_equal row.id, publish.id
    assert_empty row.retryable_ids
  end

  test "reserve and dispatch commit once and roll back together with the original order" do
    template = enable
    proof = receipt(@binding, template)
    assert_equal :recorded, Subscriptions.receive!(proof)
    assert_equal :duplicate, Subscriptions.receive!(proof)
    assert_equal 1, remaining(@binding, template)
    staff_booking
    before = Notifications::DeliveryWorker.jobs.size
    Order.transaction(requires_new: true) do
      assert_kind_of Notification, publish
      assert_equal 0, remaining(@binding, template)
      raise ActiveRecord::Rollback
    end
    assert_empty Notification.where(event: INVITED)
    assert_equal before, Notifications::DeliveryWorker.jobs.size
    assert_equal 1, remaining(@binding, template)
    row = publish
    assert_equal 0, remaining(@binding, template)
    assert_equal before + 1, Notifications::DeliveryWorker.jobs.size
    assert_equal row.id, publish.id
    assert_equal :duplicate, Subscriptions.receive!(proof)
    deliver(row)
    assert_equal "sent", row.status
    assert_equal 0, remaining(@binding, template)
    assert_equal 1, @channel.sent.size
  end

  test "only an explicit unused result releases one reservation once" do
    template = enable
    grant(@binding, template)
    staff_booking
    row = publish
    @channel.decision = :unused
    deliver(row)
    assert_equal "failed", row.status
    assert_empty row.retryable_ids
    assert_equal 1, remaining(@binding, template)
    assert_equal row.id, publish.id
    assert_equal 1, @channel.sent.size
  end

  test "an interrupted channel keeps the reservation with no replay or reroute" do
    template = enable
    grant(@binding, template)
    second = bind(@alternative)
    grant(@alternative, second)
    staff_booking
    row = publish
    assert_equal @binding.id, row.payload.dig("target", "user_app_id")
    @channel.decision = :interrupted
    deliver(row)
    assert_predicate row, :uncertain?
    assert_empty row.retryable_ids
    assert_equal 0, remaining(@binding, template)
    assert_equal 1, remaining(@alternative, second)
    refute_includes row.response_data.to_json, "internal only"
    assert_equal row.id, publish.id
    assert_equal 1, @channel.sent.size
  end

  test "accepting the appointment cancels an outstanding invitation before any delivery" do
    template = enable
    grant(@binding, template)
    staff_booking
    row = publish
    accept_staff_order
    deliver(row)
    assert_predicate row, :disabled?
    assert_empty @channel.sent
    assert_equal 1, remaining(@binding, template)
    assert_nil publish
  end

  test "a verified revocation during preflight supersedes queued and replayed grants" do
    template = enable
    proof = receipt(@binding, template)
    Subscriptions.receive!(proof)
    staff_booking
    row = publish
    @channel.check = -> { Subscriptions.receive!(receipt(@binding, template, decision: "revoke")) }
    deliver(row)
    assert_predicate row, :disabled?
    assert_equal :duplicate, Subscriptions.receive!(proof)
    assert_equal 0, remaining(@binding, template)
    assert_empty @channel.sent
  end

  test "a declined long template falls back to an independent one-off and never a second route" do
    template = enable
    grant(@binding, template)
    long = bind(@alternative, "long")
    grant(@alternative, long, "long")
    Subscriptions.receive!(receipt(@alternative, long, "long", decision: "decline"))
    staff_booking
    row = publish
    assert_equal @binding.id, row.payload.dig("target", "user_app_id")
    assert_equal false, ledger(@alternative, long)["active"]
    @channel.decision = :rejected
    deliver(row)
    assert_equal "failed", row.status
    assert_equal 0, remaining(@binding, template)
    assert_empty row.retryable_ids
    assert_equal 1, @channel.sent.size
  end

  test "the same invitation and its due reminder are two nodes but each goes to a single entry" do
    first = enable
    second = enable(@alternative, "once", REMINDER)
    grant(@binding, first)
    grant(@alternative, second)
    staff_booking
    assert_nil publish(REMINDER)
    deliver(publish)
    travel_to @row.invitation_due - 2.minutes do
      row = publish(REMINDER)
      assert_equal row.id, publish(REMINDER).id
      deliver(row)
    end
    assert_equal [ @binding.id, @alternative.id ], @channel.sent.map(&:second)
    assert_equal [ 0, 0 ], [ remaining(@binding, first), remaining(@alternative, second) ]
    travel_to(@row.invitation_due + 1.second) { assert_nil publish(REMINDER) }
  end

  test "only the latest accepted contact change sends and the real API never exposes its contents" do
    template = enable(@alternative, "long", CONTACT)
    grant(@alternative, template, "long")
    staff_booking
    accept_staff_order
    first = change("等待测试样本甲")
    second = change("等待测试样本乙")
    deliver(first)
    assert_predicate first, :disabled?
    deliver(second)
    assert_equal "sent", second.status
    assert_equal @alternative.id, @channel.sent.sole.second
    assert_equal second.id, Notice.publish(Log.where(action: CONTACT).order(:id).last.id).id
    traces = [ second.payload, second.response_data, @channel.sent.sole.last ].to_json
    [ "等待测试", @row.order_no, @buyer.nickname, @binding.openid, @alternative.openid,
      @patient.name, @hospital.name, @patient.id_number, @taker.phone ].each { |value| refute_includes traces, value }
  end

  test "a rebound identity cannot move old permissions or a queued notification to its new owner" do
    template = enable
    proof = receipt(@binding, template)
    Subscriptions.receive!(proof)
    staff_booking
    row = publish
    original = @worker.reload.login_profile
    UserApp.where(id: @binding.id).update_all(user_id: @other.id)
    @other.update!(login_profile: original)
    assert_raises(Unavailable) { Subscriptions.receive!(proof) }
    assert_raises(Unavailable) { Subscriptions::Ledger.new(@other, @binding.reload, template, "once") }
    deliver(row)
    assert_predicate row, :disabled?
    assert_empty @channel.sent
    assert_equal original, @other.reload.login_profile
  end

  test "cross-platform, disabled or conflicting account membership cannot provide a route" do
    template = enable
    grant(@binding, template)
    @alternative.update!(unionid: "other-union")
    refute Subscriptions.eligible?(@binding)
    @alternative.update!(unionid: @binding.unionid)
    @group.update!(settings: {})
    refute Subscriptions.eligible?(@binding)
    app = App.create!(provider: "douyin", app_type: "mini_program", appid: @program.appid, nickname: "测试渠道", status: "active")
    identity = UserApp.create!(app: app, user: User.create!(platform: "douyin"), openid: @binding.openid)
    refute Subscriptions.eligible?(identity)
    assert_raises(Unavailable) { grant(identity, template) }
    @binding.update!(status: "disabled")
    staff_booking
    assert_equal :pending, publish
    assert_empty @channel.sent
  end

  test "the switch, manager, application and live template revision must still match" do
    assert_raises(Unavailable) { bind(actor: @desk) }
    stale = Settings.revision(INVITED)
    template = enable
    grant(@binding, template)
    assert_raises(Unavailable) { Settings.switch!(event: INVITED, enabled: false, revision: stale, actor: @manager) }
    assert_raises(Unavailable) { bind(@binding, "once", INVITED, mapping: { thing1: "tip" }) }
    staff_booking
    row = publish
    @channel.templates[[ @program.id, template ]] = @channel.templates.fetch([ @program.id, template ]).with(revision: "changed")
    deliver(row)
    assert_predicate row, :disabled?
    assert_empty @channel.sent
    assert_equal 1, remaining(@binding, template)
    Settings.switch!(event: INVITED, enabled: false, revision: Settings.revision(INVITED), actor: @manager)
    assert_equal row.id, publish.id
    assert_equal false, Settings.current(INVITED)["enabled"]
  end

  test "a copied event cannot bypass worker checks by switching to plain customer service text" do
    staff_booking
    copy = Notifications.dispatch(event: INVITED, subject: @row, target: { channel_type: "wechat_official_account",
      app_id: @program.id, user_app_id: @binding.id }, messages: [ { id: "text", type: "text", content: { text: "测试" } } ],
      idempotency_key: "attempt")
    deliver(copy)
    assert_predicate copy, :disabled?
    assert_empty copy.retryable_ids
    assert_empty @channel.sent
  end

  test "the existing account closure shape is preserved and unverified legacy counts cannot create a grant" do
    template = enable
    grant(@binding, template)
    data = ledger(@binding, template)
    assert_equal %w[active grants remaining], data.keys.sort
    assert_kind_of String, data["grants"].sole
    profile = @worker.login_profile.deep_dup
    profile["subscriptions"][@binding.id.to_s][template] = { "active" => true, "grants" => [ "tap" ], "remaining" => 50 }
    @worker.update!(login_profile: profile)
    staff_booking
    assert_equal :pending, publish
    assert_empty Notification.where(event: INVITED)
  end

  test "a new template definition under the same identifier cannot inherit an older vote" do
    template = enable
    grant(@binding, template)
    travel 1.second
    assert_equal template, bind
    staff_booking
    assert_equal :pending, publish
    assert_empty Notification.where(event: INVITED)
    assert_equal 1, remaining(@binding, template)
  end

  test "a failed template lookup releases the hold but a timed out send does not" do
    template = enable
    grant(@binding, template)
    staff_booking
    row = publish
    @channel.check = -> { raise HttpConnection::Unavailable }
    deliver(row)
    assert_predicate row, :disabled?
    assert_equal 1, remaining(@binding, template)
    assert_empty @channel.sent
  end

  test "a permission obtained before the reminder does not backfill the original invitation" do
    original = enable
    due = enable(@binding, "once", REMINDER)
    staff_booking
    travel 1.minute
    grant(@binding, original)
    grant(@binding, due)
    assert_equal :pending, publish
    travel_to(@row.invitation_due - 2.minutes) { deliver(publish(REMINDER)) }
    assert_equal due, @channel.sent.sole.last.fetch("template_id")
    assert_equal 1, remaining(@binding, original)
    assert_equal 0, remaining(@binding, due)
  end

  test "a disabled original identity may not redirect a queued one-off onto an active second application" do
    first = enable
    second = bind(@alternative)
    grant(@binding, first)
    grant(@alternative, second)
    staff_booking
    row = publish
    @binding.update!(status: "disabled")
    deliver(row)
    assert_predicate row, :disabled?
    assert_equal [ 1, 1 ], [ remaining(@binding, first), remaining(@alternative, second) ]
    assert_equal row.id, publish.id
    assert_empty @channel.sent
  end

  test "a revoked permission cannot reappear after the original account and identity are reactivated" do
    template = enable
    grant(@binding, template)
    @binding.update!(status: "disabled")
    @worker.update!(status: "disabled")
    assert_raises(Unavailable) { grant(@binding, template) }
    assert_equal :recorded, Subscriptions.receive!(receipt(@binding, template, decision: "revoke"))
    @worker.reload.update!(status: "active")
    @binding.reload.update!(status: "active")
    assert_equal 0, remaining(@binding, template)
    staff_booking
    assert_equal :pending, publish
    assert_empty Notification.where(event: INVITED)
  end

  test "lost channel access cannot publish a new switch and a stale queued task cannot move to another app" do
    template = enable
    grant(@binding, template)
    staff_booking
    row = publish
    select_channel(nil)
    assert_raises(Unavailable) do
      Settings.switch!(event: INVITED, enabled: true, revision: Settings.revision(INVITED), actor: @manager)
    end
    deliver(row)
    assert_predicate row, :disabled?
    assert_equal 1, remaining(@binding, template)
    assert_empty @channel.sent
  end

  private

  def select_channel(value)
    Subscriptions.define_singleton_method(:channel) { value }
  end

  def bind(identity = @binding, kind = "once", event = INVITED, actor: @manager, mapping: nil)
    app = identity.app.reload
    template = "#{event}-#{kind}"
    @channel.templates[[ app.id, template ]] = Subscriptions::Template.new(app.id, template, kind, "v1", %w[thing1 time2])
    fields = mapping || { thing1: "tip", time2: event == CONTACT ? "occurred_at" : "deadline" }
    Settings.bind!(app: app, event: event, kind: kind, template_id: template, mapping: fields,
      revision: Settings.revision(event), actor: actor)
    template
  end

  def enable(identity = @binding, kind = "once", event = INVITED)
    template = bind(identity, kind, event)
    Settings.switch!(event: event, enabled: true, revision: Settings.revision(event), actor: @manager,
      lead_minutes: (3 if event == REMINDER))
    template
  end

  def receipt(identity, template, kind = "once", decision: "accept")
    envelope = Object.new
    @channel.verified[envelope] = Subscriptions::Grant.new(identity.app.id, identity.id, identity.user_id, identity.openid,
      template, kind, SecureRandom.hex, Time.current, decision)
    envelope
  end

  def grant(identity, template, kind = "once") = Subscriptions.receive!(receipt(identity, template, kind))
  def ledger(identity, template) = @worker.reload.login_profile.dig("subscriptions", identity.id.to_s, template)
  def remaining(identity, template) = ledger(identity, template).fetch("remaining")

  def publish(event = INVITED)
    log = Log.find_by!(target_type: "Order", target_id: @row.id, action: INVITED)
    Notice.publish(log.id, event == REMINDER)
  end

  def deliver(row)
    2.times { Notifications::DeliveryWorker.new.perform(row.id) }
    row.reload
  end

  def change(remark)
    post staff_path("appointments/#{@row.order_no}/contact", @apps.first),
      params: { version: version, remark: remark }, headers: @buyer_headers, as: :json
    assert_response :ok
    Notice.publish(Log.where(action: CONTACT).order(:id).last.id)
  end
end
