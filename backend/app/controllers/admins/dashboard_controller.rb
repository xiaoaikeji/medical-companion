module Admins
  class DashboardController < BaseController
    def index
      return unless user_access.coordinate_orders?

      now = Time.current
      @day = now.to_date
      @role = if user_access.global_admin? && user_access.statistics?
        :chief
      elsif current_admin.role == "customer_service"
        :support
      else
        :operations
      end
      @kinds = SharedTasks.kinds(user_access)
      tasks = SharedTasks.new(user_access, now)
      orders = DashboardOrders.new(user_access, now, tasks)
      @tasks = tasks.summary.slice(*@kinds.keys, "overdue")
      if @role == :support
        @priorities = orders.priorities
        @priority_count = orders.priority_count
      else
        @progress = orders.progress
        if @role == :chief
          @trend = orders.trend
          @apps = App.where(status: "active").count
          @messages = Notification.where(status: "failed").count
        else
          @arrangements = orders.arrangements
        end
      end
    rescue ActiveRecord::QueryCanceled, ActiveRecord::ConnectionTimeoutError, ActiveRecord::ConnectionNotEstablished => error
      Rails.logger.warn("工作台暂时无法加载 (#{error.class})")
      @unavailable = true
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
