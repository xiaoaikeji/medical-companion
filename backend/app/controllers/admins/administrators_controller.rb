module Admins
  class AdministratorsController < BaseController
    STATUSES = { "enabled" => "启用", "disabled" => "停用" }.freeze

    before_action :require_super_admin!

    helper_method :list_context

    def index
      scope = Admin.order(:id)
      @query = params[:q].to_s.strip
      @status = params[:status].presence_in(STATUSES.keys)
      scope = scope.where(enabled: @status == "enabled") if @status
      if @query.present?
        scope = scope.where("username ILIKE :term OR name ILIKE :term", term: "%#{Admin.sanitize_sql_like(@query)}%")
      end
      @pagy, @administrators = pagy(scope)
    end

    def new
      @administrator = Admin.new
    end

    def create
      @administrator = Admin.new(administrator_params)
      saved = @administrator.with_operation_log("admin.create", actor: current_admin, request: request) do
        @administrator.save
      end
      if saved
        redirect_to admins_administrators_path(list_context), notice: "管理员已创建", status: :see_other
      else
        render :new, status: :unprocessable_content
      end
    end

    def edit
      @administrator = Admin.find(params[:id])
    end

    def update
      @administrator = Admin.find(params[:id])
      @form_revision = params.dig(:administrator, :revision).to_s
      if Admin.update_managed(@administrator, administrator_params, actor: current_admin, request: request, expected_revision: @form_revision)
        redirect_to admins_administrators_path(list_context), notice: "管理员已更新", status: :see_other
      elsif @administrator.errors.of_kind?(:base, :stale)
        @form_revision = nil
        render :edit, status: :conflict
      else
        render :edit, status: :unprocessable_content
      end
    end

    private

    def list_context = params.permit(:q, :status, :page)

    def administrator_params
      values = params.require(:administrator).permit(:username, :name, :role, :enabled, :password, :password_confirmation).to_h
      values.except!("password", "password_confirmation") if Admin.blank_password?(values["password"])
      values
    end
  end
end
