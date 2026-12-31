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
      staff_keys = MiniProgramPresentation::STAFF_TABS.keys.index_with { %i[label sort_order enabled] }
      input = params.expect(presentation: [ :appearance, :lock_version,
        { tabs: tab_keys, staff_tabs: staff_keys, service_banner: MiniProgramPresentation::BANNER_FIELDS,
          service_shortcuts: MiniProgramPresentation::SERVICE_SHORTCUTS.keys,
          second_banner: MiniProgramPresentation::BANNER_FIELDS.excluding(:button),
          second_shortcuts: MiniProgramPresentation::SECOND_SHORTCUTS.keys,
          home_promo: MiniProgramPresentation::BANNER_FIELDS,
          home_shortcuts: MiniProgramPresentation::HOME_SHORTCUTS.keys } ])
      current = MiniProgramPresentation.for(@app)
      @presentation = MiniProgramPresentation.new(appearance: input[:appearance], tabs: input[:tabs]&.to_h,
        staff_tabs: input[:staff_tabs]&.to_h || current.staff_tabs,
        service_banner: current.service_banner, service_shortcuts: current.service_shortcuts,
        second_banner: current.second_banner, second_shortcuts: current.second_shortcuts,
        home_promo: current.home_promo, home_shortcuts: current.home_shortcuts, home_saved: current.home_saved)
      @presentation.edit_shortcuts(input[:service_shortcuts].to_h) if input.key?(:service_shortcuts)
      @presentation.edit_banner(input[:service_banner].to_h) if input.key?(:service_banner)
      @presentation.edit_shortcuts(input[:second_shortcuts].to_h, second: true) if input.key?(:second_shortcuts)
      @presentation.edit_banner(input[:second_banner].to_h, second: true) if input.key?(:second_banner)
      @presentation.inherit_home(current.appearance)
      @presentation.edit_home_shortcuts(input[:home_shortcuts].to_h) if input.key?(:home_shortcuts)
      @presentation.edit_home_promo(input[:home_promo].to_h) if input.key?(:home_promo)
      # Editors opened before these entries were added do not submit their rows.
      %w[service order people].each do |key|
        @presentation.tabs[key] = current.tabs.fetch(key) if @presentation.tabs && !@presentation.tabs.key?(key)
      end
      @presentation_version = input[:lock_version]
      @app.with_lock do
        Category.synchronize!(shared: true) if %i[service_shortcuts second_shortcuts home_shortcuts].any? { |key| input.key?(key) }
        next unless @presentation.valid?

        raise ActiveRecord::StaleObjectError.new(@app, "update") if @app.lock_version.to_s != @presentation_version.to_s

        settings = @presentation.settings
        if MiniProgramPresentation.for(@app).settings != settings
          @app.update!(page_presentation: settings)
          Log.record!(category: "app", action: "app.page_presentation", actor: current_admin, target: @app, request: request)
        end
      end
      return render :show, status: :unprocessable_content if @presentation.errors.any?

      redirect_to appearance_path, notice: "小程序外观和底部导航已保存", status: :see_other
    rescue ActiveRecord::StaleObjectError
      redirect_to appearance_path, alert: "应用配置已变更，请核对后重新保存", status: :see_other
    end

    private

    helper_method :banner_services, :shortcut_categories

    def appearance_path
      admins_mini_program_appearance_path({ app_id: @app.id, position: @position }.compact)
    end

    def shortcut_categories(selected)
      @shortcut_categories ||= MiniProgramPresentation.shortcut_categories.order(:sort_order, :id).pluck(:name, :id)
        .map { |name, id| [ "#{name} · ##{id}", id ] }
      return @shortcut_categories if !selected || @shortcut_categories.any? { |_, id| id == selected }

      [ [ "原分类不可用 · ##{selected}", selected ], *@shortcut_categories ]
    end

    def banner_services(selected)
      @banner_services ||= Service.for_sale.order(:sort, :id).pluck(:name, :code, :id).map do |name, code, id|
        [ "#{name} · #{code}", id ]
      end
      return @banner_services if !selected || @banner_services.any? { |_, id| id == selected }

      [ [ "原项目不可售 · ##{selected}", selected ], *@banner_services ]
    end

    def load_apps
      @apps = App.wechat_mini_programs.order(:nickname, :appid)
      # Kept for the way back to page configuration.
      @position = params[:position] if Link::POSITIONS.key?(params[:position])
      @app = if params[:app_id].present? || action_name == "update"
        @apps.find(params[:app_id])
      elsif params[:choose].blank?
        @apps.detect(&:accessible?) || @apps.first
      end
    end
  end
end
