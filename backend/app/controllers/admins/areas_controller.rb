module Admins
  class AreasController < DirectoryController
    def index
      scope = filter_area(Area.matching(@filters[:q]))
      scope = scope.where(enabled: @filters[:status] == "enabled") if @filters[:status]
      @pagy, @areas = directory_page(scope.order(enabled: :desc).by_position.preload(parent: :parent))
    end

    def show
      @record = Area.find(params[:id])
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
