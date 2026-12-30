module Admins
  class UsersController < BaseController
    STATUSES = { "active" => "正常", "disabled" => "已停用", "cancelled" => "已注销" }.freeze
    FOLLOW_STATUSES = { "subscribed" => "已关注", "unsubscribed" => "已取消关注" }.freeze

    def index
      @apps = user_access.apps.select(:id, :provider, :app_type, :appid, :nickname).order(:id)
      @selected_app = selected_app
      @official_account_selected = @selected_app&.wechat_official_account?
      @filters = {
        q: user_list_query,
        status: params[:status].presence_in(STATUSES.keys),
        app_id: @selected_app&.id,
        follow_status: (@official_account_selected ? params[:follow_status].presence_in(FOLLOW_STATUSES.keys) : nil)
      }.compact

      rows = visible_users
      rows = rows.select("users.login_profile -> 'region' AS first_region") if user_access.profile?
      if @selected_app
        app_users = user_access.identities.for_app(@selected_app)
        if @filters[:follow_status]
          app_users = app_users.joins(:official_account_fan)
            .where(official_account_fans: { subscribed: @filters[:follow_status] == "subscribed" })
        end
        rows = rows.where(id: app_users.select(:user_id))
      end
      rows = rows.where(status: @filters[:status]) if @filters[:status]
      rows = rows.matching_identity(@filters[:q], verified_mobile: user_access.mobile?) if @filters[:q]

      rows = rows.order(User.arel_table[:last_login_at].desc.nulls_last) if user_access.profile?
      @pagy, @users = paged_list(rows.order(id: :desc))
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
        if user_access.sync_fans?
          @can_sync_fans = Wechat::AccessToken.configured?(@selected_app)
          @fan_sync = OfficialAccountFanSync.where(app: @selected_app).order(id: :desc).first
        end
      end
    end

    def show
      rows = visible_users.select(:user_no)
      rows = rows.select(:login_profile) if user_access.profile?
      if (app = selected_app)
        rows = rows.where(id: user_access.identities.for_app(app).select(:user_id))
      end
      @user = rows.find(params[:id])
      if Taker.manage?(current_admin, user_access)
        @taker = Taker.live.select(:id, :status, :nickname).find_by(user_id: @user.id)
      elsif current_admin.role == "customer_service"
        personnel = Taker.live.select(:id, :status).find_by(user_id: @user.id)
        @review_result = personnel&.review_result
      end
      if (record = @taker || personnel)
        # Do not pass history, proof references or internal opinions to the user page.
        @skill_results = record.taker_skills.review_results
      end
      @identities = identities.where(user_id: @user.id)
        .select(:status)
        .preload(:official_account_fan)
      @identities = @identities.select(:openid, :unionid) if user_access.identifiers?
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
      if user_access.visits?
        owner = Log.where(source: "user", actor_type: "User", actor_id: @user.id)
        visits = owner.where(category: "mini_program", action: "mini_program.entry", target_type: "UserApp", target_id: @identities.map(&:id))
        history_page = params[:history_page] if params[:history_page].to_s.match?(/\A[1-9]\d{0,8}\z/)
        @history_pagy, @history = paged_list(visits.order(created_at: :desc, id: :desc), page: history_page, page_key: "history_page")
      end
      @list_context = list_page_params.merge(
        status: params[:status].presence_in(STATUSES.keys),
        follow_status: params[:follow_status].presence_in(FOLLOW_STATUSES.keys), app_id: app&.id, q: user_list_query
      ).compact
    end

    private

    def selected_app
      id = user_app_filter_id
      user_access.apps.find(id) if id
    end

    def visible_users
      rows = user_access.users.select(:id, :platform, :nickname, :avatar_url, :status)
      rows = rows.select(:mobile, :mobile_verified_at) if user_access.mobile?
      rows = rows.select(:last_login_at) if user_access.profile?
      rows
    end

    def identities
      user_access.identities.select(:id, :user_id, :provider, :appid, :sign_in_count, :last_sign_in_at, :first_entry,
        "apps.id AS app_id", "apps.app_type", "apps.nickname AS app_name").order(:id)
    end
  end
end
