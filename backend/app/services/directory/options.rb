module Directory
  class Options
    def initialize(user = nil)
      @previous = user.login_profile["last_area_id"] if user
    end

    def result
      options = Area.opened.order(is_hot: :desc).by_position.preload(parent: :parent).map do |area|
        { id: area.id, name: area.fullname, path: area.full_path, hot: area.is_hot? }
      end
      live = options.pluck(:id)
      choice = Directory.id(@previous).presence_in(live)
      fallback = Directory.booking.settings["default_area_id"].presence_in(live)
      current = choice || fallback || (live.first if live.one?)
      invalid = @previous.present? && choice.nil?
      { areas: options, current_area_id: current, can_switch: live.many?, needs_selection: current.nil? && live.any?,
        previous_unavailable: invalid, confirm_service_location: invalid,
        notice: (invalid ? "上次所选地区已暂停预约，新订单请先确认实际服务地点" : nil),
        message: (live.empty? ? "暂无可预约地区" : nil) }
    end
  end
end
