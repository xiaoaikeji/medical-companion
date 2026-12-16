module Admins::DashboardHelper
  def dashboard_metrics
    items = [
      [ "用户总数", @users, admins_users_path, :users ],
      [ "今日新增用户", @new_users.last, admins_users_path, :chart ]
    ]
    if current_admin.super_admin?
      items << [ "已启用应用", @apps, admins_apps_path(status: "active"), :device_mobile ]
      items << [ "失败通知", @messages, admins_notifications_path, :alert ]
    end
    items
  end
end
