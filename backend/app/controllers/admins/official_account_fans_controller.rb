module Admins
  class OfficialAccountFansController < BaseController
    before_action :require_super_admin!, only: :sync

    def index
      accounts = App.wechat_official_accounts.order(:id)
      app = params[:app_id].present? ? accounts.find(params[:app_id]) : accounts.first
      redirect_to admins_users_path(user_list_params(app))
    end

    def show
      app = App.wechat_official_accounts.find(params[:app_id])
      fan = OfficialAccountFan.for_app(app).preload(:user_app).find(params[:id])
      redirect_to admins_user_path(fan.user_app.user_id, user_list_params(app))
    end

    def sync
      app = App.wechat_official_accounts.find(params[:app_id])
      path = admins_users_path(user_list_params(app))
      started = Wechat::OfficialAccountFans.new(app).request_sync!(current_admin, request: request)
      redirect_to path, notice: started ? "已开始同步，稍后刷新本页查看结果" : "该公众号正在同步", status: :see_other
    rescue Wechat::Error => error
      redirect_to path, alert: error.message, status: :see_other
    end

    private

    def user_list_params(app)
      permitted = params.permit(:q, :status, :follow_status, :page).to_h.symbolize_keys.compact_blank
      if permitted[:status].in?(UsersController::FOLLOW_STATUSES.keys)
        permitted[:follow_status] ||= permitted.delete(:status)
      end
      permitted[:app_id] = app.id if app
      permitted
    end
  end
end
