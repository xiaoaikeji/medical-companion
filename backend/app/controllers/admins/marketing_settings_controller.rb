module Admins
  class MarketingSettingsController < BaseController
    include MarketingAccess

    def show
      @settings = Marketing::Configuration.current(@kind)
    end

    def update
      @settings = params.expect(defaults: %i[version days reason]).to_h
      Marketing::Configuration.defaults!(@kind, actor: current_admin, version: @settings["version"],
        days: @settings["days"], reason: @settings["reason"])
      redirect_to admins_marketing_settings_path(@kind), notice: "已保存#{Marketing.label(@kind)}设置", status: :see_other
    rescue Marketing::Error, ActiveRecord::ActiveRecordError => e
      flash.now[:alert] = marketing_error(e)
      render :show, status: :unprocessable_content
    end
  end
end
