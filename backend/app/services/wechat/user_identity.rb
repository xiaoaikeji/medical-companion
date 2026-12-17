module Wechat
  module UserIdentity
    module_function

    def sharing_group(app, lock: false)
      return unless app&.provider == "wechat"

      MiniProgramLoginSettings.trusted_group(app.appid, lock: lock)
    end

    def allowed_peer_appids(app, group)
      return [] unless app&.provider == "wechat" && group.is_a?(Array) && group.size >= 2 && group.include?(app.appid)

      apps = App.wechat_accounts.where(appid: group).select(:id, :appid, :open_platform_account_id).to_a
      confirmed_group?(apps, group) ? apps.map(&:appid) : []
    end

    def confirmed_group?(apps, group)
      return false if group.size < 2 || apps.size != group.size

      platforms = apps.map(&:open_platform_account_id).uniq
      platforms.size == 1 && platforms.first.present?
    end

    def lock_unionid!(unionid)
      normalized = unionid.to_s.strip.presence
      return unless normalized

      # A new binding in either app must see the other transaction's committed identity.
      key = Digest::SHA256.digest("peizhen.wechat.unionid.#{normalized}").unpack1("q>")
      UserApp.connection_pool.with_connection { |connection| connection.execute("SELECT pg_advisory_xact_lock(#{key})") }
    end

    def find_shared_users(app, group, unionid, exclude_user_id: nil)
      normalized = unionid.to_s.strip.presence
      return [] unless normalized

      peer_appids = allowed_peer_appids(app, group)
      return [] if peer_appids.size < 2

      scope = UserApp.where(provider: "wechat", appid: peer_appids, unionid: normalized)
      scope = scope.where.not(user_id: exclude_user_id) if exclude_user_id
      ids = scope.distinct.limit(2).pluck(:user_id)
      return [] if ids.empty?

      User.where(id: ids).order(:id).to_a
    end
  end
end
