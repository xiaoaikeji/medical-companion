module Admins
  class UsersController < BaseController
    STATUSES = { "active" => "正常", "disabled" => "已停用" }.freeze
    FOLLOW_STATUSES = { "subscribed" => "已关注", "unsubscribed" => "已取消关注" }.freeze

    def index
      @apps = App.select(:id, :provider, :app_type, :appid, :nickname).order(:id)
      @selected_app = App.find(params[:app_id]) if params[:app_id].present?
      @official_account_selected = @selected_app&.wechat_official_account?
      @filters = {
        q: params[:q].to_s.strip.presence,
        status: params[:status].presence_in(STATUSES.keys),
        app_id: @selected_app&.id,
        follow_status: (@official_account_selected ? params[:follow_status].presence_in(FOLLOW_STATUSES.keys) : nil)
      }.compact

      rows = User.select(:id, :platform, :nickname, :avatar_url, :mobile, :mobile_verified_at, :status, :last_login_at,
                         "users.login_profile -> 'region' AS first_region")
      if @selected_app
        app_users = UserApp.for_app(@selected_app)
        if @filters[:follow_status]
          app_users = app_users.joins(:official_account_fan)
            .where(official_account_fans: { subscribed: @filters[:follow_status] == "subscribed" })
        end
        rows = rows.where(id: app_users.select(:user_id))
      end
      rows = rows.where(status: @filters[:status]) if @filters[:status]
      rows = rows.matching_identity(@filters[:q], verified_mobile: true) if @filters[:q]

      @pagy, @users = pagy(rows.order(User.arel_table[:last_login_at].desc.nulls_last, id: :desc))
      @identities_by_user = identities.where(user_id: @users.map(&:id)).preload(:official_account_fan).group_by(&:user_id)
      @list_context = @filters.merge(page: (@pagy.page if @pagy.page > 1)).compact

      if @official_account_selected
        @fans_by_user = @users.each_with_object({}) do |user, map|
          identity = @identities_by_user.fetch(user.id, []).find do |item|
            item.provider == @selected_app.provider && item.appid == @selected_app.appid
          end
          map[user.id] = identity.official_account_fan if identity&.official_account_fan
        end
        @channels = OfficialAccountQrcode.where(
          app: @selected_app,
          scene: @fans_by_user.values.filter_map(&:qr_scene).uniq
        ).pluck(:scene, :name).to_h
        @joined_mini_program_user_ids = @users.each_with_object(Set.new) do |user, set|
          if @identities_by_user.fetch(user.id, []).any? { |item| item.provider == "wechat" && item.app_type == "mini_program" && item.sign_in_count.to_i > 0 }
            set << user.id
          end
        end
        if current_admin.super_admin?
          @can_sync_fans = Wechat::AccessToken.configured?(@selected_app)
          @fan_sync = OfficialAccountFanSync.where(app: @selected_app).order(id: :desc).first
        end
      end
    end

    def show
      @user = User.find(params[:id])
      @identities = identities.where(user_id: @user.id)
        .select(:status, :last_sign_in_at)
        .preload(:official_account_fan)
      @identities = @identities.select(:openid, :unionid) if current_admin.super_admin?
      oa_app_ids = @identities.filter_map { |identity| identity.app_id if identity.app_type == "official_account" }.uniq
      oa_scenes = @identities.filter_map { |identity| identity.official_account_fan&.qr_scene }.uniq
      @fan_channels_by_app = if oa_app_ids.any? && oa_scenes.any?
        OfficialAccountQrcode.where(app_id: oa_app_ids, scene: oa_scenes).pluck(:app_id, :scene, :name)
          .each_with_object({}) { |(app_id, scene, name), map| (map[app_id] ||= {})[scene] = name }
      else
        {}
      end
      @logged_in_mini_program = @identities.any? do |identity|
        identity.provider == "wechat" && identity.app_type == "mini_program" && identity.sign_in_count.to_i > 0
      end
      owner = Log.where(source: "user", actor_type: "User", actor_id: @user.id)
      visits = owner.where(category: "mini_program", action: "mini_program.entry", target_type: "UserApp", target_id: @identities.map(&:id))
      @history_pagy, @history = pagy(visits.order(created_at: :desc, id: :desc), page_key: "history_page")
      @list_context = params.permit(:q, :status, :follow_status, :app_id, :page)
    end

    private

    def identities
      UserApp.joins(:app).select(:id, :user_id, :provider, :appid, :sign_in_count, :first_entry,
        "apps.id AS app_id", "apps.app_type", "apps.nickname AS app_name").order(:id)
    end
  end
end
