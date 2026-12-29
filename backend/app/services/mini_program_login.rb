class MiniProgramLogin
  class Disabled < StandardError; end
  class AccountDisabled < StandardError; end
  class IdentityConflict < StandardError; end
  class SharingChanged < StandardError; end

  def initialize(app, provider: Wechat::MiniProgramLoginClient.new)
    @app = app
    @provider = provider
  end

  def call(code, context: {}, ip: nil)
    started = Time.current.floor(6)
    original_group = Wechat::UserIdentity.sharing_group(@app)
    confirmed = @provider.identity(@app, code)
    openid = confirmed.openid
    unionid = confirmed.unionid.to_s.strip.presence
    attempts = 0
    begin
      attempts += 1
      UserApp.transaction(requires_new: true) do
        @app.lock!("FOR SHARE")
        raise Disabled unless @app.accessible?
        @provider.check_credentials!(@app, confirmed)

        peers = unionid && Wechat::UserIdentity.sharing_group(@app, lock: "FOR SHARE")
        if unionid && original_group != peers
          raise SharingChanged, "应用的用户共享设置已变更，请重新登录"
        end
        Wechat::UserIdentity.lock_unionid!(unionid) if peers
        bindings = UserApp.for_app(@app)
        new_account = false
        identity = bindings.lock.find_by(openid: openid)
        unless identity
          candidates = peers ? Wechat::UserIdentity.find_shared_users(@app, peers, unionid) : []
          raise IdentityConflict if candidates.size > 1
          user = candidates.first
          raise IdentityConflict if user && (user.status == "cancelled" || bindings.exists?(user_id: user.id))
          new_account = user.nil?
          identity = bindings.create!(app: @app, user: user || User.create!(platform: @app.provider), openid: openid)
        end
        user = identity.user.lock!
        if user.status == "cancelled"
          raise IdentityConflict unless original_group == Wechat::UserIdentity.sharing_group(@app, lock: "FOR SHARE")
          AccountHandover::Registration.new(@app, confirmed, identity, user, original_group).challenge!
        end
        # A login started on the former account must never authorize its successor.
        handover = AccountHandover.where(user_app_id: identity.id).order(id: :desc).first
        if handover
          raise IdentityConflict if handover.created_at >= started || handover.to_user_id != user.id ||
            (identity.unionid.present? && unionid.present? && identity.unionid != unionid)
        end
        self.class.check_account!(identity, user)
        now = Time.current
        effective_unionid = unionid || identity.unionid
        identity.update!(unionid: effective_unionid, last_sign_in_at: now, sign_in_count: identity.sign_in_count + 1)
        user.update!(last_login_at: now)
        if peers && effective_unionid.present?
          other_users = Wechat::UserIdentity.find_shared_users(@app, peers, effective_unionid, exclude_user_id: user.id)
          peer_appids = Wechat::UserIdentity.allowed_peer_appids(@app, peers)
          if other_users.size == 1
            Wechat::FanUserMerger.merge_pure_fan!(other_users.first, into: user, allowed_appids: peer_appids,
              unionid: effective_unionid, reason: "mini_program_login_backfill")
          end
        end
        PeizhenCoupons.welcome(user, @app) if new_account
        session = MiniProgramSession.issue!(identity)
        if (ip || context.present?) && !StarterDemo.enabled?
          ActiveRecord.after_all_transactions_commit { MiniProgramVisit.record(identity, context, ip: ip) }
        end
        session.merge(user_no: user.user_no)
      end
    rescue ActiveRecord::RecordNotUnique
      # The losing first login (or a colliding public user number) rolls back its whole transaction.
      retry if attempts < 3
      raise IdentityConflict, cause: nil
    end
  end

  def self.check_account!(identity, user)
    raise AccountDisabled unless identity.status == "active" && user.status == "active" && user.platform == identity.provider
  end
end
