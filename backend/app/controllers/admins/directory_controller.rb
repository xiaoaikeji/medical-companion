module Admins
  class DirectoryController < BaseController
    before_action :check_directory_access
    helper_method :manage_directory?, :revision_for
    rescue_from Directory::Change::Denied, with: :directory_denied
    rescue_from Directory::Change::Conflict, BusinessReferences::LookupError do |error|
      redirect_to list_path, alert: error.message, status: :see_other
    end
    rescue_from ActiveRecord::StatementInvalid, ActiveRecord::RecordNotSaved do
      redirect_to list_path, alert: "修改未保存，请刷新后重试", status: :see_other
    end

    private

    def check_directory_access
      readonly = action_name.in?(%w[index show]) && controller_name.in?(%w[areas hospitals booking_settings])
      return directory_denied unless manage_directory? || (readonly && directory_readable?)

      @booking = Directory.booking
      @default_id = @booking.settings["default_area_id"]
      @directory_open = @booking.settings["hospital_enabled"] == true
      @area_list = controller_name == "areas" || controller_name.start_with?("directory_") && params[:kind].in?(%w[area default_area_id])
      @filters = params.permit(:q, :status, :location_id).to_h.symbolize_keys.compact_blank
      @filters[:q] = @filters[:q].strip.first(100) if @filters[:q]
      @statuses = @area_list ? { "enabled" => "已开放", "disabled" => "未开放" } :
        { "enabled" => "已启用", "disabled" => "已停用", "archived" => "已归档" }
      @filters.delete(:status) unless @statuses.key?(@filters[:status])
      @context = @filters.merge(list_page_params)
    end

    def directory_denied
      render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden
    end

    def manage_directory? = Directory::Change.manage?(user_access, current_admin)
    def revision_for(kind, record) = Directory::Change.revision(kind, record, @booking)
    def change = Directory::Change.new(actor: current_admin, revision: params[:revision])
    def list_path(context = @context) = @area_list ? admins_areas_path(context) : admins_hospitals_path(context)

    def directory_page(scope)
      pagination, records = pagy(scope, page: @context.fetch(:page, 1).to_i)
      if pagination.page <= pagination.last
        @revisions = Directory::Change.revisions(@area_list ? "area" : "hospital", records, @booking) if manage_directory?
        return [ pagination, records ]
      end

      flash.keep
      redirect_to list_path(@context.merge(page: (pagination.last if pagination.last > 1)))
      nil
    end

    def filter_area(scope)
      return scope unless @filters[:location_id]
      @location = Area.find(Directory.id(@filters[:location_id]))
      @area_list ? scope.where(parent_id: @location.id) : scope.where(area_id: Area.subtree_ids(@location))
    end

    def saved(message = "已保存")
      redirect_to list_path, notice: message, status: :see_other
    end
  end
end
