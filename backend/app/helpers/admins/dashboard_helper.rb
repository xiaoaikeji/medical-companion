module Admins::DashboardHelper
  def task_number(row)
    return "评价 ##{row.task_no}" if row.task_kind == "low"
    return "关联 #{row.related_count} 笔" if row.related_count > 1

    return if row.task_status == "purchase" && row.task_no.start_with?("benefit.")

    row.task_no
  end

  def task_detail_link(row, context)
    label = "查看原单"
    url = if row.leave_person
      label = "查看申请"
      admins_leave_path("#{row.leave_person}-#{row.task_no}", context.merge(anchor: "leave-order-#{row.id}"))
    elsif row.task_status == "purchase"
      admins_benefit_path("plan", row.id, context)
    elsif row.task_status.in?(%w[fee level])
      label = "查看会员" if row.task_status == "level"
      context[:fee_id] = row.id if row.task_status == "fee"
      admins_user_membership_path(row.target_id, context)
    else
      admins_order_path(row.target_id || row.id, context)
    end
    admin_action_link label, url, icon: :eye, classes: "btn-sm btn-info"
  end

  def dashboard_metrics
    return [] unless user_access.statistics?

    items = [
      [ "用户总数", @users, admins_users_path, :users ],
      [ "今日新增用户", @new_users.last, admins_users_path, :chart ]
    ]
    if user_access.global_admin?
      items << [ "已启用应用", @apps, admins_apps_path(status: "active"), :device_mobile ]
      items << [ "失败通知", @messages, admins_notifications_path, :alert ]
    end
    items
  end
end
