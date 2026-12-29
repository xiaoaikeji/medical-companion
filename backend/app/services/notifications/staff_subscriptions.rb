module Notifications
  # Independent of buyer official-account notifications. The adapter owns
  # platform verification. No login request or client result is a receipt.
  module StaffSubscriptions
    EVENTS = (%w[appointment.invited appointment.invitation_reminder appointment.contact_changed] +
      Appointments::StaffChangeNotice::TIPS.keys).freeze
    KINDS = %w[long once].freeze
    CHANNEL = "wechat_staff_subscription"

    # Internal contracts only. They do not describe the platform's wire format.
    Template = Data.define(:app_id, :id, :kind, :revision, :fields)
    Grant = Data.define(:app_id, :identity_id, :user_id, :openid, :template_id, :kind, :event_id, :time, :decision) do
      def inspect = "#<StaffSubscriptions::Grant>"
    end

    class Unavailable < Notifications::Error
      def initialize = super("人员订阅的应用、模板或授权待核实")
    end

    # Fail closed until a verified platform adapter is installed.
    def self.channel = nil

    def self.receive!(envelope)
      grant = channel&.verify(envelope)
      raise Unavailable unless grant.is_a?(Grant) && grant.user_id.is_a?(Integer) && grant.identity_id.is_a?(Integer) &&
        grant.app_id.is_a?(Integer) && grant.openid.is_a?(String) && grant.openid.present? &&
        grant.template_id.is_a?(String) && grant.template_id.present? && KINDS.include?(grant.kind) &&
        grant.event_id.is_a?(String) && grant.event_id.present? && grant.time.is_a?(Time) && grant.time <= Time.current &&
        grant.decision.in?(%w[accept decline revoke])

      User.transaction do
        identity = UserApp.lock.find_by(id: grant.identity_id, provider: "wechat", user_id: grant.user_id, openid: grant.openid)
        user = User.lock.find_by(id: grant.user_id, platform: "wechat", status: %w[active disabled])
        raise Unavailable unless user && identity && identity.app.id == grant.app_id &&
          identity.app.code_capable? && [ user.created_at, identity.created_at ].max <= grant.time

        # A revocation received during suspension must survive reactivation.
        if grant.decision == "accept"
          raise Unavailable unless user.status == "active" && eligible?(identity) && Taker.live.exists?(user_id: user.id, status: [ 1, 4 ]) &&
            Settings.authorized?(identity.app, grant)
        end
        Ledger.new(user, identity, grant.template_id, grant.kind).record!(grant)
      end
    end

    # Start from the worker's actual user_id. Never look up a different
    # user by phone or infer authority from the buyer's app or a session.
    def self.eligible?(identity)
      app = identity.app
      return false unless identity.status == "active" && identity.openid.present? && app&.code_capable? &&
        Appointments::NoticeAccount.verified?(app)
      bindings = UserApp.where(user_id: identity.user_id, provider: "wechat")
      group = Wechat::UserIdentity.sharing_group(app)
      return true if !group && bindings.where(appid: App.wechat_mini_programs.select(:appid)).one?
      peers = Wechat::UserIdentity.allowed_peer_appids(app, group)
      return false unless peers.include?(app.appid) && identity.unionid.present?
      return false if bindings.where(appid: App.wechat_mini_programs.select(:appid)).where.not(appid: peers).exists?
      bindings.where(appid: peers).where.not(unionid: [ nil, "" ]).distinct.pluck(:unionid) == [ identity.unionid ] &&
        Wechat::UserIdentity.find_shared_users(app, group, identity.unionid).map(&:id) == [ identity.user_id ]
    rescue AppConfiguration::Invalid
      false
    end
  end
end
