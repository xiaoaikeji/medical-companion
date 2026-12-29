require "sidekiq/testing"
require_relative "mini_program_staff_orders"
require_relative "wechat_http_test"

module StaffSubscriptionSetup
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

  def prepare_subscriptions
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

  def restore_subscriptions
    Subscriptions.define_singleton_method(:channel, @original) if @original
    remove_wechat_stubs
  end

  private

  def select_channel(value)
    Subscriptions.define_singleton_method(:channel) { value }
  end

  def bind(identity = @binding, kind = "once", event = INVITED, actor: @manager, mapping: nil)
    app = identity.app.reload
    template = "#{event}-#{kind}"
    change = Appointments::StaffChangeNotice::TIPS.key?(event)
    keys = change ? %w[thing1] : %w[thing1 time2]
    @channel.templates[[ app.id, template ]] = Subscriptions::Template.new(app.id, template, kind, "v1", keys)
    mapping ||= { thing1: "tip" } if change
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
end
