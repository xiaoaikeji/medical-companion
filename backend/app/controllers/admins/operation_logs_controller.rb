module Admins
  class OperationLogsController < BaseController
    STATUSES = {
      "started" => [ "已开始", "info" ],
      "success" => [ "成功", "success" ],
      "failed" => [ "失败", "danger" ],
      "skipped" => [ "已跳过", "secondary" ]
    }.freeze

    def index
      @status_options = STATUSES.transform_values(&:first)
      @filters = filter_params
      scope = visible_logs
      @action_options = AdminsHelper::LOG_ACTIONS
      @action_options = @action_options.except(*Log::DIRECTORY_TARGETS.keys) unless directory_log_access?
      if user_access.global_admin? && !@filters.key?(:directory_target)
        @actor_options = Admin.where(id: scope.where(actor_type: "Admin").select(:actor_id)).order(:username)
      end
      scope = scope.where(actor_type: "Admin", actor_id: @filters[:actor_id]) if @filters[:actor_id]
      scope = scope.where(action: @filters[:operation]) if @filters[:operation]
      scope = scope.where(status: @filters[:status]) if @filters[:status]
      # 旧筛选链接可能只指定起始或截止日。
      @date_range = @filters[:date_range]
      if @date_range.nil? && (@filters[:from] || @filters[:to])
        @date_range = [ @filters[:from], @filters[:to] ].join(" – ")
      end
      days = list_filter_days(@date_range)
      return render :index, status: :unprocessable_content unless days

      scope = scope.where(created_at: days.begin.in_time_zone..) if days.begin
      scope = scope.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end

      @pagy, @logs = pagy(scope.order(created_at: :desc, id: :desc))
      @list_context = @filters.merge(page: (@pagy.page if @pagy.page > 1)).compact
      @actors = Admin.where(id: @logs.filter_map { |log| log.actor_id if log.actor_type == "Admin" }).index_by(&:id)
      load_directory_objects(@logs)
    end

    def show
      @filters = filter_params
      @log = visible_logs.find(params[:id])
      @details = OperationLogDetails.for(@log)
      @actor = Admin.find_by(id: @log.actor_id) if @log.actor_type == "Admin"
      @request_metadata_visible = user_access.global_admin? || (@log.actor_type == "Admin" && @log.actor_id == current_admin.id)
      @list_context = @filters.merge(list_page_params)
      load_directory_objects([ @log ])
    end

    private

    def directory_log_access? = Directory::Change.manage?(user_access, current_admin)

    def visible_logs
      scope = Log.operations_visible_to(current_admin, access: user_access)
      return scope unless directory_log_access? && Log::DIRECTORY_TARGETS.key?(@filters[:operation])

      directory = Log.directory_changes.where(action: @filters[:operation])
      directory = directory.where(target_id: @filters[:directory_target]) if @filters[:directory_target]
      directory = directory.where(actor_id: @filters[:actor_id]) if @filters[:actor_id]
      scope.where(id: directory.select(:id))
    end

    def filter_params
      filters = params.permit(:operation, :status, :date_range, :from, :to).to_h.compact_blank
      directory = directory_log_access? && Log::DIRECTORY_TARGETS.key?(filters[:operation])
      if params.key?(:directory_target)
        id = Directory.id(params[:directory_target])
        raise ActiveRecord::RecordNotFound unless directory && id

        filters[:directory_target] = id
      end
      actor = Directory.id(params[:actor_id]) if user_access.global_admin? || directory
      filters[:actor_id] = actor if actor
      filters
    end

    def load_directory_objects(logs)
      targets = logs.select(&:directory_change?).group_by(&:target_type)
      @log_areas = Area.where(id: targets.fetch("Area", []).map(&:target_id)).preload(parent: :parent).index_by(&:id)
      @log_hospitals = Hospital.where(id: targets.fetch("Hospital", []).map(&:target_id)).index_by(&:id)
    end
  end
end
