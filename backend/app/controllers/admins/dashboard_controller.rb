module Admins
  class DashboardController < BaseController
    def index
      @logs = Log.operations_visible_to(current_admin, access: user_access, include_memberships: user_access.statistics?).order(id: :desc).limit(6)
      return unless user_access.statistics?

      users = user_access.users
      @users = users.count
      @days = (6.days.ago.to_date..Date.current).to_a
      counts = users.where(created_at: @days.first.in_time_zone..)
        .group("DATE(created_at AT TIME ZONE 'Asia/Shanghai')").count
      @new_users = @days.map { |day| counts.fetch(day, 0) }
      return unless user_access.global_admin?

      @apps = App.where(status: "active").count
      @messages = Notification.where(status: "failed").count
    end
  end
end
