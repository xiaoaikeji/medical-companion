module Admins
  class AreasController < DirectoryController
    def index
      scope = filter_area(Area.matching(@filters[:q]))
      scope = scope.where(enabled: @filters[:status] == "enabled") if @filters[:status]
      @pagy, @areas = directory_page(scope.order(enabled: :desc).by_position.preload(parent: :parent))
    end

    def status
      enabled = params.expect(:enabled)
      change.area(params[:id], { enabled: enabled })
      saved(enabled.in?(%w[1 true]) ? "地区入口已开放" : "地区入口已关闭")
    rescue ActiveRecord::RecordInvalid => error
      redirect_to list_path, alert: error.record.errors.full_messages.to_sentence, status: :see_other
    end

    def show
      @record = Area.find(params[:id])
      if Taker.manage?(current_admin, user_access)
        @primary_count = Taker.live.where(area_id: @record.id).count
        @coverage_count = Taker.covering(@record).count
      end
      @back = list_path
      render "admins/directory/show"
    end

    def edit
      @area = Area.find(params[:id])
      @effective_area = @area
      @revision = revision_for("area", @area)
    end

    def update
      @area = change.area(params[:id], params.require(:area).permit(:sort, :is_hot, :enabled, :note))
      saved
    rescue ActiveRecord::RecordInvalid => error
      @area = error.record
      Area.uncached do
        @effective_area = Area.find(@area.id)
        @default_id = Directory.booking.settings["default_area_id"]
      end
      @revision = params[:revision]
      render :edit, status: :unprocessable_content
    end
  end
end
