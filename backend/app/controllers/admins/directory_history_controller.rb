module Admins
  class DirectoryHistoryController < DirectoryController
    def index
      @kind = params[:kind]
      @record = case @kind
      when "area" then Area.find(params[:target])
      when "hospital" then Hospital.find(params[:target])
      when "default_area_id", "hospital_enabled" then @booking
      else raise ActiveRecord::RecordNotFound
      end
      @subject = case @record
      when Area then @record.full_path
      when Hospital then @record.name
      else Directory::Change::ACTIONS.fetch(@kind)
      end
      prior = @filters.merge(page: Directory.id(params[:return_page])).compact
      @history_params = @context.except(:page).merge(target: Directory.id(params[:target]), return_page: prior[:page]).compact
      @back = if Directory::Change::SETTING_KEYS.include?(@kind)
        admins_booking_settings_path
      else
        list_path(prior)
      end
      @back_label = Directory::Change::SETTING_KEYS.include?(@kind) ? "返回预约设置" : "返回列表"
      rows = Directory::Change.history(@kind, @record)
      @operators = rows.distinct.pluck(Arel.sql("details ->> 'operator'"), :actor_id).sort_by(&:first)
      @operator = Directory.id(params[:actor_id])
      rows = rows.where(actor_id: @operator) if @operator
      @range = params[:date_range].to_s.first(60)
      days = list_filter_days(@range)
      return render :index, status: :unprocessable_content unless days
      rows = rows.where(created_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end
      @pagy, @changes = pagy(rows.order(id: :desc))
      ids = @changes.flat_map do |log|
        %w[before after].flat_map { |key| log.details.fetch(key).values_at("area_id", "default_area_id") }
      end
      @paths = Area.where(id: ids.compact.uniq).preload(parent: :parent).index_by(&:id)
    end
  end
end
