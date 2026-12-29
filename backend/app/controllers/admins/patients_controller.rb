module Admins
  class PatientsController < BaseController
    before_action :load_owner

    def index
      @filters = { document: params[:document].presence_in(%w[id insurance]) }.compact
      rows = Patient.active.where(user_id: @user.id)
      @total = rows.count
      rows = rows.where(id_number: nil) if @filters[:document] == "id"
      rows = rows.where(insurance_number: nil) if @filters[:document] == "insurance"
      @pagy, page = paged_list(rows.order(id: :desc))
      @patients = page.for_admin
      @context = @filters.merge(page: (@pagy.page if @pagy.page > 1), back: @back).compact_blank
    end

    def show
      @patient = Patient.for_admin.where(user: @user).find(Directory.id(params[:id]))
      @context = list_page_params.merge(document: params[:document].presence_in(%w[id insurance]), back: @back).compact_blank
      @return = [ "返回家庭档案", admins_user_patients_path(@user, @context) ]
      if params[:from_log]
        log = Log.operations_visible_to(current_admin, access: user_access)
          .where(category: "patients", target_type: "Patient", target_id: @patient.id).find(Directory.id(params[:from_log]))
        filters = params.fetch(:back, ActionController::Parameters.new).permit(:operation, :status, :page, :actor_id, :date_range, :from, :to)
        @context = { from_log: log.id, back: filters }
        @return = [ "返回日志详情", admins_operation_log_path(log, filters) ]
      end
      if Catalog.access(current_admin, "service", user_access).include?(:read)
        services = Service.supplying.order(:sort, :id)
        @services = services.pluck(:name, :id)
        @service = services.find(Directory.id(params[:service_id])) if params[:service_id].present?
      elsif params[:service_id].present?
        head :forbidden
      end
    end

    private

    def load_owner
      raise ActionController::BadRequest if params[:back] && !params[:back].is_a?(ActionController::Parameters)
      @back = user_list_context(params[:back])
      rows = user_access.users
      if (app_id = @back["app_id"])
        rows = rows.where(id: user_access.identities.where(apps: { id: app_id }).select(:user_id))
      end
      @user = rows.select(:id, :user_no, :platform, :nickname).find(Directory.id(params[:user_id]))
    end
  end
end
