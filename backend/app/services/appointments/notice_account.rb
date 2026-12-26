module Appointments
  # The sharing group proves account ownership. Only an explicit selection
  # on this mini program chooses a sender.
  class NoticeAccount
    def initialize(source)
      @source = source
      @setting = Setting.find_or_initialize_by(key: "appointment_notice_account:#{source.id}")
    end

    def id = @setting.settings["account_id"]
    def version = @setting.settings["revision"]

    def self.verified?(app)
      return false unless app&.status == "active"
      authorization = app.app_authorization
      return false if authorization&.revoked_at
      return false if app.wechat_official_account? && authorization&.original_id.present? && authorization.original_id != app.wechat_original_id
      AppConfiguration.new(app).credential_status == "已验证"
    end

    def self.manager?(actor)
      return false unless actor.is_a?(Admin) && actor.persisted?
      current = Admin.lock("FOR SHARE").find_by(id: actor.id)
      Setting.lock("FOR SHARE").find_by(key: "admin_user_access:#{actor.id}")
      current && Admins::UserAccess.new(current).global_admin?
    end

    def changed_after?(event) = @setting.updated_at && @setting.updated_at > event.created_at

    def peers
      @peers ||= Wechat::UserIdentity.allowed_peer_appids(@source, Wechat::UserIdentity.sharing_group(@source))
    end

    def account
      return unless id && @source.code_capable? && self.class.verified?(@source)
      app = App.wechat_official_accounts.find_by(id: id, appid: peers)
      app if self.class.verified?(app) && app.open_platform_account_id == @setting.settings["platform_id"]
    end

    def options
      choices = App.wechat_official_accounts.where(appid: peers).order(:nickname, :id).select { |app| self.class.verified?(app) }
      names = choices.map(&:display_name).tally
      rows = choices.map { |app| [ names[app.display_name] > 1 ? "#{app.display_name} · ##{app.id}" : app.display_name, app.id ] }
      if id && !account
        rows.reject! { |_, value| value == id }
        rows << [ "#{App.wechat_official_accounts.find_by(id: id)&.display_name || '原公众号'}（暂不可用）", id ]
      end
      [ [ "未设置", "" ], *rows ]
    end

    # Called under the source app lock in the same transaction as app.update.
    def change!(value, actor)
      invalid! unless @source.code_capable? && value.is_a?(String) && value.match?(/\A(?:[1-9]\d{0,17})?\z/) &&
        self.class.manager?(actor)
      return false if id.to_s == value
      @setting.settings = { "account_id" => value.presence&.to_i, "platform_id" => @source.open_platform_account_id,
        "revision" => SecureRandom.uuid }
      invalid! if id && !account
      @setting.save!
      @source.touch
      true
    end

    private

    def invalid!
      @source.errors.add(:base, "请核对管理权限、两端凭据和用户共享设置，选择同一开放平台下的可用公众号")
      raise ActiveRecord::RecordInvalid, @source
    end
  end
end
