module Admins
  class PointSettingsController < BaseController
    before_action :require_configuration
    rescue_from Points::Denied, with: -> { head :forbidden }
    rescue_from Points::Mismatch, with: ->(error) { render plain: error.message, status: :conflict }

    def show
      @form = Points::Settings.current
      @form.expired_point_days = PeizhenPoints.expired_point_days if Points.policy == PeizhenPoints
    end

    def update
      @form = Points::Settings.new(params.expect(point_settings: %i[valid_days expired_point_days revision reason redeem per_yuan cap reward]))
      @form.save!(current_admin, confirmation: params[:subsidy_confirmation])
      redirect_to admins_point_settings_path, notice: "设置已保存", status: :see_other
    rescue PeizhenForecast::Review => error
      @forecast = error
      render :show, status: :unprocessable_content
    rescue Points::Conflict => error
      @form.errors.add(:base, error.message)
      render :show, status: :conflict
    rescue Points::Denied, Points::Mismatch
      raise
    rescue Points::Error
      render :show, status: :unprocessable_content
    rescue ActiveRecord::RecordNotSaved, ActiveRecord::StatementInvalid, ActiveRecord::RecordInvalid
      @form.errors.add(:base, "设置未保存，请核对后重试")
      render :show, status: :unprocessable_content
    end

    private

    def require_configuration
      return head :not_found unless Points.enabled?
      return head :forbidden unless Points.access(current_admin, user_access).include?(:configure)
      head :not_acceptable unless request.negotiate_mime([ Mime[:html] ])
    end
  end
end
