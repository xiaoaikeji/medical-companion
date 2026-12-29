module Admins
  class NotificationsController < BaseController
    before_action :require_super_admin!

    def index
      case params[:view]
      when "group_skips"
        scope = Log.where(source: "system", action: "notification.group_skipped")
        @pagy, @group_skips = pagy(scope.order(id: :desc))
      when "interval_skips"
        scope = Log.where(source: "webhook", action: "notification.reply_interval_skipped", target_type: "App")
        @pagy, @interval_skips = pagy(scope.order(id: :desc))
        @accounts = App.wechat_official_accounts.where(id: @interval_skips.map(&:target_id)).index_by(&:id)
      else
        rows = Notification.order(id: :desc)
        rows = rows.where(status: "failed") if params[:view] == "failed"
        @pagy, @notifications = paged_list(rows)
      end
    end

    helper_method :notification_context

    def show
      @notification = Notification.find(params[:id])
    end

    def retry_failed
      row = Notification.find(params[:id])
      Notifications.retry_failed!(row, ids: params[:message_ids], actor: current_admin, request: request)
      redirect_to admins_notification_path(row, notification_context), notice: "失败消息已安排补发", status: :see_other
    rescue Notifications::Error => error
      redirect_to admins_notification_path(row, notification_context), alert: error.message, status: :see_other
    end

    private

    def notification_context
      params[:view] == "failed" ? list_page_params.merge(view: "failed") : list_page_params
    end
  end
end
