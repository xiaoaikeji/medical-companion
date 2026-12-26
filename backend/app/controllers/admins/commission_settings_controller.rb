module Admins
  class CommissionSettingsController < BaseController
    before_action -> { head :forbidden unless CommissionSettings.allowed?(user_access, current_admin) }

    def show
      @form = CommissionSettings.current(current_admin)
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      redirect_to admins_root_path, alert: error.message
    end

    def update
      values = params.expect(commission_settings: [ :revision, :reason, *CommissionSettings::FIELDS.keys.map(&:to_sym) ])
      @form = CommissionSettings.new(values)
      @form.save!(current_admin, preview: params[:forecast_preview] == "1", confirmation: params[:subsidy_confirmation])
      redirect_to admins_commission_settings_path, notice: "佣金设置已保存", status: :see_other
    rescue Patients::Denied, ActiveRecord::RecordNotFound
      head :forbidden
    rescue PeizhenForecast::Review => error
      @forecast = error
      render :show, status: error.token ? :unprocessable_content : :ok
    rescue Catalog::Error, ActiveRecord::ActiveRecordError => error
      @form.errors.add(:base, error.is_a?(Catalog::Error) ? error.message : "未保存，请刷新后重新核对")
      render :show, status: :unprocessable_content
    end
  end
end
