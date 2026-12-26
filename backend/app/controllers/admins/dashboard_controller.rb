module Admins
  class DashboardController < BaseController
    def index
      @tasks = SharedTasks.new(user_access).summary if user_access.coordinate_orders?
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

    def tasks
      return head :forbidden unless user_access.coordinate_orders?

      @kinds = SharedTasks.kinds(user_access)
      raise ActiveRecord::RecordNotFound if SharedTasks::KINDS.key?(params[:desk]) && !@kinds.key?(params[:desk])
      @apps = OrderList.app_options(user_access)
      source = user_app_filter_id&.to_i
      raise ActiveRecord::RecordNotFound if source && !@apps.key?(source)

      query = params.permit(:q)[:q]&.strip&.first(100).presence
      @filters = SharedTasks.filters(params).merge(app_id: source, q: query).compact
      rows = SharedTasks.new(user_access).list(@filters)
      # Count and page from the same snapshot, even when other staff finish a case.
      page = list_page_params[:page].to_i.clamp(1, 999_999_999)
      limit = 20
      @records = rows.select("orders.*, COUNT(*) OVER () AS task_count").offset((page - 1) * limit).limit(limit).to_a
      count = @records.first&.task_count || (page > 1 ? rows.count : 0)
      @pagy = Pagy::Offset.new(count: count, page: page, limit: limit)
      return redirect_to admins_tasks_path(@filters.merge(page: @pagy.last)) if page > @pagy.last

      @context = @filters.merge(page: (@pagy.page if @pagy.page > 1)).compact
    end
  end
end
