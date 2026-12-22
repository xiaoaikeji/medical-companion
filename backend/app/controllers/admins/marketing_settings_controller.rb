module Admins
  class MarketingSettingsController < BaseController
    include MarketingAccess

    def show
      @settings = Marketing::Configuration.current(@kind)
    end

    def update
      @settings = params.expect(defaults: %i[version days reason gift_hours points reissue_days]).to_h
      Marketing::Configuration.defaults!(@kind, actor: current_admin, version: @settings["version"],
        reissue_days: @settings["reissue_days"], days: @settings["days"], gift_hours: @settings["gift_hours"], points: @settings["points"], reason: @settings["reason"])
      redirect_to admins_marketing_settings_path(@kind), notice: "已保存#{Marketing.label(@kind)}设置", status: :see_other
    rescue Marketing::Error, ActiveRecord::ActiveRecordError => e
      flash.now[:alert] = marketing_error(e)
      render :show, status: :unprocessable_content
    end
  end
end
