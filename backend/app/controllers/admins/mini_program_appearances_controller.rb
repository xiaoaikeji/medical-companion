module Admins
  class MiniProgramAppearancesController < BaseController
    skip_before_action :refresh_storage_configuration
    before_action :require_super_admin!
    before_action :load_apps

    def show
      @presentation = MiniProgramPresentation.for(@app) if @app
    end

    def update
      tab_keys = MiniProgramPresentation::TABS.keys.index_with { %i[label sort_order enabled] }
      input = params.expect(presentation: [ :appearance, :lock_version, { tabs: tab_keys } ])
      @presentation = MiniProgramPresentation.new(input.except(:lock_version).to_h)
      # An editor opened before the feedback entry was added only submits the original two rows.
      if @presentation.tabs && !@presentation.tabs.key?("feedback")
        @presentation.tabs["feedback"] = MiniProgramPresentation.for(@app).tabs.fetch("feedback")
      end
      @presentation_version = input[:lock_version]
      unless @presentation.valid?
        return render :show, status: :unprocessable_content
      end

      @app.with_lock do
        raise ActiveRecord::StaleObjectError.new(@app, "update") if @app.lock_version.to_s != @presentation_version.to_s

        settings = @presentation.settings
        if MiniProgramPresentation.for(@app).settings != settings
          @app.update!(page_presentation: settings)
          Log.record!(category: "app", action: "app.page_presentation", actor: current_admin, target: @app, request: request)
        end
      end
      redirect_to admins_mini_program_appearance_path(app_id: @app.id), notice: "小程序外观和底部导航已保存", status: :see_other
    rescue ActiveRecord::StaleObjectError
      redirect_to admins_mini_program_appearance_path(app_id: @app.id), alert: "应用配置已变更，请核对后重新保存", status: :see_other
    end

    private

    def load_apps
      @apps = App.wechat_mini_programs.order(:nickname, :appid)
      @app = if params[:app_id].present? || action_name == "update"
        @apps.find(params[:app_id])
      else
        @apps.detect(&:accessible?) || @apps.first
      end
    end
  end
end
