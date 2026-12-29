class AccountHandover
  class Registration
    class Required < StandardError
      attr_reader :confirmation

      def initialize(confirmation)
        @confirmation = confirmation
        super("请本人确认重新注册")
      end
    end

    def self.register!(app, input)
      provider = Wechat::MiniProgramLoginClient.new
      group = Wechat::UserIdentity.sharing_group(app)
      proof = provider.identity(app, input.fetch("code"))
      ApplicationRecord.uncached do
        UserApp.transaction(requires_new: true) do
          app.lock!
          raise MiniProgramLogin::Disabled unless app.accessible?
          provider.check_credentials!(app, proof)
          raise MiniProgramLogin::IdentityConflict unless group == Wechat::UserIdentity.sharing_group(app, lock: "FOR SHARE")
          Wechat::UserIdentity.lock_unionid!(proof.unionid) if group
          binding = UserApp.for_app(app).lock.find_by!(openid: proof.openid)
          owner = binding.user.lock!
          new(app, proof, binding, owner, group).register!(input.fetch("confirmation"))
        end
      end
    end

    def initialize(app, proof, binding, owner, group)
      @app, @proof, @binding, @old, @group = app, proof, binding, owner, group
    end

    def inspect = "#<AccountHandover::Registration>"

    # Called from the ordinary login lock before any write or session issue.
    def challenge!
      verify!
      raise Required.new(confirmation)
    rescue ActiveRecord::RecordNotFound, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked,
        ActiveRecord::SerializationFailure, TypeError, KeyError, ArgumentError, Marketing::Error
      conflict!
    end

    def register!(value)
      digest = Appointments::Checkout.fingerprint(value)
      prior = AccountHandover.find_by(confirmation_digest: digest, user_app_id: @binding.id)
      if prior
        conflict! unless @old.id == prior.to_user_id && @old.status == "active" && @binding.status == "active"
        @old = User.lock.find(prior.from_user_id)
      end
      verify!
      if prior
        conflict! unless @successor&.id == prior.to_user_id
        return result(prior, nil)
      end

      conflict! unless @binding.user_id == @old.id && ActiveSupport::SecurityUtils.secure_compare(confirmation, value)
      transfer!(digest)
    end

    private

    def verify!
      conflict! unless @old.platform == "wechat" && @old.status == "cancelled" && @binding.status == "active" &&
        @binding.openid == @proof.openid && (@binding.unionid.blank? || @binding.unionid == @proof.unionid)
      @receipt = AccountClosure.find_by(user_id: @old.id)
      @bindings = UserApp.where(user_id: @old.id).order(:id).lock("FOR UPDATE NOWAIT").to_a
      conflict! unless @bindings.all? { |row| row.sessions.empty? && row.role_sessions.empty? }
      conflict! unless AccountClosure::Clearance.new(@old, @bindings).settled?(@receipt)
      previous = AccountHandover.where(from_user_id: @old.id).order(:id).to_a
      ids = previous.map(&:to_user_id).uniq
      conflict! if ids.many?
      @successor = User.lock.find(ids.first) if ids.one?
      if @successor
        conflict! unless @successor.platform == "wechat" && @successor.status == "active"
        conflict! unless AccountHandover.ancestors_of(@successor.id).first == @old.id
      end
      verify_peers!(previous)
      verify_visits!
    end

    def verify_peers!(previous)
      siblings = @successor ? UserApp.where(user_id: @successor.id).order(:id).lock("FOR UPDATE NOWAIT").to_a : []
      rows = @bindings + siblings
      conflict! unless rows.map(&:id).include?(@binding.id) && rows.map(&:id).include?(@receipt.user_app_id)
      conflict! unless (previous.map(&:user_app_id) - siblings.map(&:id)).empty?
      conflict! if rows.any? { |row| row.provider != "wechat" || row.status != "active" || !row.app&.code_capable? }
      conflict! if OfficialAccountFan.exists?(user_app_id: rows.map(&:id))
      # The settings reader normally treats malformed groups as independent
      # logins. A handover needs affirmative, unambiguous configuration.
      settings = Setting.where(key: "wechat").lock("FOR SHARE").pick(:settings)
      configured = settings&.fetch(MiniProgramLoginSettings::FIELD, []) || []
      conflict! unless configured == MiniProgramLoginSettings.groups(configured)
      unless @group
        conflict! unless rows.one?
        return
      end

      # A group name, phone number or stored UnionID alone never proves a peer.
      members = App.wechat_accounts.where(appid: @group).order(:id).lock("FOR SHARE NOWAIT").to_a
      conflict! unless @proof.unionid.present? && Wechat::UserIdentity.confirmed_group?(members, @group)
      conflict! unless rows.all? { |row| @group.include?(row.appid) && row.unionid == @proof.unionid }
      peers = UserApp.where(provider: "wechat", appid: @group, unionid: @proof.unionid)
        .order(:id).lock("FOR UPDATE NOWAIT").to_a
      conflict! unless peers.map(&:id) == rows.map(&:id).sort
    end

    def verify_visits!
      owners = [ @old.id, @successor&.id, *AccountHandover.ancestors_of(@old.id) ].compact
      visitors = Log.where(action: "mini_program.entry", target_type: "UserApp", target_id: @binding.id)
        .distinct.pluck(:actor_type, :actor_id)
      conflict! unless visitors.all? { |type, id| type == "User" && owners.include?(id) }
      entry = @binding.first_entry
      return if entry == {}

      conflict! unless entry.is_a?(Hash) && (entry.keys - %w[launch_scene channel_scene]).empty? &&
        Log.exists?(action: "mini_program.entry", target_type: "UserApp", target_id: @binding.id,
          actor_type: "User", actor_id: @binding.user_id, details: entry)
    end

    def confirmation
      data = [ @app.id, @app.appid, @app.open_platform_account_id, @group, @proof.credential_revision,
        @binding.id, @binding.openid, @proof.unionid, @old.id, @old.session_version, @receipt.number, @successor&.id ]
      verifier = Rails.application.message_verifier("mini-program/reregistration-v1")
      Appointments::Checkout.fingerprint(verifier.generate(Appointments::Checkout.fingerprint(data.to_json)))
    end

    def transfer!(digest)
      now = Time.current.floor(6)
      account = @successor || User.create!(platform: "wechat")
      conflict! if UserApp.for_app(@app).exists?(user_id: account.id)
      changed = UserApp.where(id: @binding.id, user_id: @old.id, status: "active").update_all(user_id: account.id,
        sessions: {}, role_sessions: {}, first_entry: {}, sign_in_count: 1, last_sign_in_at: now,
        unionid: @proof.unionid, updated_at: now)
      conflict! unless changed == 1 && @binding.reload.user_id == account.id
      event = AccountHandover.create!(from_user: @old, to_user: account, user_app: @binding,
        confirmation_digest: digest, reason: "reregistration", created_at: now)
      account.update!(last_login_at: now)
      PeizhenCoupons.welcome(account, @app) unless @successor
      session = MiniProgramSession.issue!(@binding).merge(user_no: account.user_no)
      Log.record!(action: "account.reregistered", category: "account", source: "user", actor: account, target: event)
      result(event, session)
    end

    def result(event, session)
      { status: "registered", user_no: event.to_user.user_no, registered_at: event.created_at.utc.iso8601(3), session: session }
    end

    def conflict! = raise MiniProgramLogin::IdentityConflict
  end
end
