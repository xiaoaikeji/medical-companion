module Admins
  class BookingSettingsController < DirectoryController
    def show
      load_effective
      @form = Directory::SettingsForm.new(booking: @booking, actor: current_admin) if manage_directory?
    end

    def update
      keys = Directory::Change::SETTING_KEYS
      values = params.require(:booking_settings).permit(*keys).to_h
      tokens = params.require(:setting_token).permit(*keys).to_h
      @form = Directory::SettingsForm.new(booking: @booking, actor: current_admin, values: values, tokens: tokens)
      requested = params[:booking_settings].keys.grep(/\Anotice_/)
      unless requested.all? { |key| Directory::Change::NOTICE_EVENTS.key?(key) && values[key].is_a?(String) }
        raise Directory::Change::Conflict, "请核对下单人公众号提醒选项"
      end
      @notice_fields = Directory::BuyerNoticeFields.new(current_admin, values: params[:buyer_rule], tokens: params[:buyer_token])
      edits = @form.edits!.merge(@notice_fields.edits!)
      change.settings(edits, confirm_close: params[:confirm_close] == "1")
      saved(edits.empty? ? "设置没有变化" : "设置已保存")
    rescue Directory::Change::Conflict => error
      failed(error.message)
    rescue ActiveRecord::ActiveRecordError
      failed("未保存，配置和历史均保留原值，请核对后重试")
    end

    private

    def load_effective
      @notice_fields ||= Directory::BuyerNoticeFields.new(current_admin)
      @effective_default = Area.opened.find_by(id: Directory.id(@booking.settings["default_area_id"]))
      @effective_hospital = @booking.settings["hospital_enabled"] == true
    end

    def failed(message)
      @form.errors.add(:base, message)
      @booking = Setting.uncached { Directory.booking }
      load_effective
      render :show, status: :unprocessable_content
    end

    def list_path(_context = @context) = admins_booking_settings_path
  end
end
