module Admins
  class HospitalsController < DirectoryController
    def index
      scope = filter_area(Hospital.matching(@filters[:q]))
      scope = case @filters[:status]
      when "archived" then scope.where.not(deleted_at: nil)
      when "enabled" then scope.selectable
      when "disabled" then scope.current.where(enabled: false)
      else scope
      end
      @pagy, @hospitals = directory_page(scope.by_position.preload(area: { parent: :parent }))
    end

    def new
      @hospital = Hospital.new
      render :edit
    end

    def status
      enabled = params.expect(:enabled)
      change.hospital(params[:id], { enabled: enabled }, action: "status")
      saved(enabled.in?(%w[1 true]) ? "院区已启用" : "院区已停用")
    rescue ActiveRecord::RecordInvalid => error
      redirect_to list_path, alert: error.record.errors.full_messages.to_sentence, status: :see_other
    end

    def show
      @record = Hospital.find(params[:id])
      @back = list_path
      render "admins/directory/show"
    end

    def edit
      @hospital = Hospital.find(params[:id])
      @revision = revision_for("hospital", @hospital)
    end

    def create
      save_campus(nil)
    end

    def update
      save_campus(params[:id])
    end

    def archive
      change.hospital(params[:id], {}, action: "archive", reason: params[:directory_reason])
      saved("已归档，院区不再可选")
    end

    def restore
      change.hospital(params[:id], {}, action: "restore", reason: params[:directory_reason])
      saved("已恢复，核对资料后请手动启用")
    rescue ActiveRecord::RecordInvalid
      redirect_to list_path, alert: "恢复失败，请核实所属地区和同名同址院区", status: :see_other
    end

    private

    def save_campus(id)
      data = params.require(:hospital).permit(:area_id, :name, :address, :sort, :enabled, :longitude, :latitude, :note, :location_confirmed, :position_action)
      @hospital = change.hospital(id, data)
      saved
    rescue ActiveRecord::RecordInvalid => error
      @hospital = error.record
      @revision = params[:revision]
      render :edit, status: :unprocessable_content
    end
  end
end
