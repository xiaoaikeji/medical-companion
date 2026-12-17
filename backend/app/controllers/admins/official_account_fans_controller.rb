module Admins
  class OfficialAccountFansController < BaseController
    before_action :require_super_admin!, only: :sync

    def index
      accounts = user_access.apps.wechat_official_accounts.order(:id)
      id = user_app_filter_id
      app = id ? accounts.find(id) : accounts.first
      redirect_to admins_users_path(user_list_params(app))
    end

    def show
      app = user_access.apps.wechat_official_accounts.find(user_app_filter_id)
      fan = OfficialAccountFan.for_app(app).where(user_app_id: user_access.identities.select(:id))
        .preload(:user_app).find(params[:id])
      redirect_to admins_user_path(fan.user_app.user_id, user_list_params(app))
    end

    def sync
      unless user_access.sync_fans?
        return render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden
      end

      app = user_access.apps.wechat_official_accounts.find(user_app_filter_id)
      path = admins_users_path(user_list_params(app))
      started = Wechat::OfficialAccountFans.new(app).request_sync!(current_admin, request: request)
      redirect_to path, notice: started ? "已开始同步，稍后刷新本页查看结果" : "该公众号正在同步", status: :see_other
    rescue Wechat::Error => error
      redirect_to path, alert: error.message, status: :see_other
    end

    private

    def user_list_params(app)
      permitted = params.permit(:status, :follow_status).to_h.symbolize_keys.merge(list_page_params, q: user_list_query).compact_blank
      if permitted[:status].in?(UsersController::FOLLOW_STATUSES.keys)
        permitted[:follow_status] ||= permitted.delete(:status)
      end
      permitted.delete(:status) unless permitted[:status].in?(UsersController::STATUSES.keys)
      permitted.delete(:follow_status) unless permitted[:follow_status].in?(UsersController::FOLLOW_STATUSES.keys)
      permitted[:app_id] = app.id if app
      permitted
    end
  end
end
