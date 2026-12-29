module Admins
  class BaseController < ApplicationController
    include DemoSubmissionGuard
    include Pagy::Method

    layout "admins"
    before_action :authenticate_admin!
    before_action :verify_enabled_admin
    before_action -> { response.headers["Cache-Control"] = "no-store" }
    before_action :refresh_storage_configuration
    rescue_from StarterDemo::SubmissionBlocked, with: :reject_demo_submission
    rescue_from IntegrationSettings::ConfigurationError do
      render file: Rails.public_path.join("503.html"), layout: false, status: :service_unavailable
    end

    helper_method :list_page_params, :user_access, :directory_readable?

    private

    def user_access
      @user_access ||= UserAccess.new(current_admin)
    end

    # The catalog is shared across mini programs. An app grant never authorizes
    # editing the catalog, viewing its history or reading another app's users.
    def directory_readable?
      return true if user_access.global?
      return false unless current_admin.role.in?(%w[operator customer_service]) && user_access.all_users_in_scope?

      @directory_readable ||= user_access.apps.wechat_mini_programs.exists?(status: "active")
    end

    # Old bookmarks can still contain a phone search after field access is
    # withdrawn. Keep it out of search inputs, detail links and redirects.
    def user_list_query
      query = params[:q].to_s.strip.presence if params[:q].is_a?(String)
      return query if user_access.mobile? || !query&.match?(/(?:\d[ 	()-]*){11}/)

      "••••"
    end

    def user_app_filter_id
      id = params[:app_id]
      return if id.nil? || id == ""
      raise ActiveRecord::RecordNotFound unless id.is_a?(String) && id.match?(/\A[1-9]\d*\z/)

      id
    end

    def demo_read_action?
      case controller_path
      when "admins/wechat_qrcodes" then action_name == "refresh"
      when "admins/poster_codes" then action_name == "create"
      end
    end

    def reject_demo_submission
      if request.format.html? && !request.xhr?
        redirect_back_or_to admins_root_path, allow_other_host: false, alert: StarterDemo::MESSAGE, status: :see_other
      else
        render json: { error: StarterDemo::MESSAGE, code: "demo_submission_blocked" }, status: :unprocessable_content
      end
    end

    def user_list_context(input)
      return {} unless input.is_a?(ActionController::Parameters)

      values = input.permit(:page, :history_page, :status, :follow_status, :app_id, :q).to_h.select { |_, value| value.is_a?(String) && value.present? }
      values.delete("history_page") unless values["history_page"]&.match?(/\A[1-9]\d{0,8}\z/)
      values.delete("page") unless values["page"]&.match?(/\A[1-9]\d{0,8}\z/)
      values.delete("status") unless Admins::UsersController::STATUSES.key?(values["status"])
      app = user_access.apps.find_by(id: values["app_id"]) if values["app_id"]&.match?(/\A[1-9]\d{0,18}\z/)
      values.delete("app_id") unless app
      values.delete("follow_status") unless app&.wechat_official_account? && Admins::UsersController::FOLLOW_STATUSES.key?(values["follow_status"])
      values.delete("q") if !user_access.mobile? && values["q"].to_s.match?(/(?:\d[ \t()-]*){11}/)
      values
    end

    # Old links may refer to a page that vanished after a filter or access change.
    def paged_list(rows, page: list_page_params[:page], page_key: "page")
      pager, items = pagy(rows, page: page || 1, page_key: page_key)
      return [ pager, items ] if pager.page <= pager.last

      pagy(rows, page: pager.last, page_key: page_key, count: pager.count)
    end

    def list_page_params
      page = params[:page]
      page.is_a?(String) && page.match?(/\A[1-9]\d{0,8}\z/) ? { page: page } : {}
    end

    # Tabler 的范围框使用短划线分隔起止日，单独选择一天时只提交一个日期。
    def list_date_range(value)
      return Range.new(nil, nil) if value.blank?

      parts = value.to_s.split(/[–至]/, 3).map(&:strip)
      raise ActionController::BadRequest, "日期范围无效" if parts.size > 2 || parts.all?(&:blank?)

      days = parts.map do |part|
        next if part.empty?
        raise ActionController::BadRequest, "日期格式无效" unless /\A\d{4}-\d{2}-\d{2}\z/.match?(part)

        Date.iso8601(part)
      end
      days.first..days.last
    rescue Date::Error
      raise ActionController::BadRequest, "日期格式无效"
    end

    # 单日期框和多日期框保留各自的原文。无效条件不参与查询，也不能按无筛选处理。
    def list_date_ranges(inputs)
      @date_errors = {}
      inputs.each_with_object({}) do |(field, value), ranges|
        range = list_date_range(value)
        if range.begin && range.end && range.begin > range.end
          @date_errors[field] = "结束日不能早于开始日"
        else
          ranges[field] = range
        end
      rescue ActionController::BadRequest => error
        @date_errors[field] = error.cause.is_a?(Date::Error) ? "日期不存在，请重新选择" : "请填写有效日期或起止范围"
      end
    end

    def list_filter_days(value)
      list_date_ranges(date_range: value)[:date_range]
    end

    def verify_enabled_admin
      return if current_admin.enabled?
      sign_out(:admin)
      redirect_to new_admin_session_path, alert: "账号已停用", status: :see_other
    end

    def require_super_admin!
      render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden unless user_access.global_admin?
    end

    def refresh_storage_configuration
      StorageConfiguration.refresh!
    end
  end
end
