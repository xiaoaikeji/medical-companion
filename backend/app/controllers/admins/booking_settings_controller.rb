module Admins
  class BookingSettingsController < DirectoryController
    SECTIONS = Directory::SettingsForm::SECTIONS

    before_action :load_section

    def show
      load_effective
      @form = Directory::SettingsForm.new(booking: @booking, actor: current_admin, keys: section_keys) if manage_directory?
    end

    def update
      # A form opened when every setting shared one page posts no section.
      keys = @scoped ? section_keys : Directory::Change::SETTING_KEYS
      values = params.require(:booking_settings).permit(*keys).to_h
      tokens = params.require(:setting_token).permit(*keys).to_h
      @form = Directory::SettingsForm.new(booking: @booking, actor: current_admin, values: values, tokens: tokens, keys: keys)
      if params.key?(:buyer_rule) || params.key?(:buyer_token) || (params[:booking_settings].keys + params[:setting_token].keys).grep(/\Anotice_/).any?
        raise Directory::Change::Conflict, "预约设置已更新，本次未保存，请刷新页面后重试"
      end
      edits = @form.edits!
      change.settings(edits, confirm_close: params[:confirm_close] == "1")
      saved(edits.empty? ? "设置没有变化" : "设置已保存")
    rescue Directory::Change::Conflict => error
      failed(error.message, error.field)
    rescue ActiveRecord::ActiveRecordError
      failed("未保存，配置和历史均保留原值，请核对后重试")
    end

    private

    def load_section
      @scoped = params[:section].present?
      @section = params[:section].presence || "conditions"
      raise ActiveRecord::RecordNotFound unless SECTIONS.key?(@section)
    end

    def section_keys = SECTIONS.fetch(@section).last

    def load_effective
      @effective_default = Area.opened.find_by(id: Directory.id(@booking.settings["default_area_id"]))
      @effective_hospital = @booking.settings["hospital_enabled"] == true
    end

    def failed(message, field = nil)
      @form.errors.add(:base, message)
      @error_field = field
      # An old one-page form can hold drafts in several groups. Show every posted
      # field again with its signed version, so none is lost or saved out of sight.
      @unsectioned = !@scoped
      @section = SECTIONS.find { |_, (_, keys)| keys.include?(field) }&.first || @section if @unsectioned
      @booking = Setting.uncached { Directory.booking }
      load_effective
      render :show, status: :unprocessable_content
    end

    def list_path(_context = @context)
      admins_booking_settings_path({ section: (@section unless @section == "conditions") }.compact)
    end
  end
end
