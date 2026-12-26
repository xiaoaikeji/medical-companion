module Admins
  # Existing bookmarks may narrow the shared operation log. DirectoryController
  # still requires directory maintenance permission before resolving the target.
  class DirectoryHistoryController < DirectoryController
    def index
      kind = params[:kind]
      target = case kind
      when "area" then Area.find(Directory.id(params[:target]))
      when "hospital" then Hospital.find(Directory.id(params[:target]))
      when *Directory::Change::NOTIFICATION_KEYS
        notifications = Setting.find_or_initialize_by(key: "notifications")
        if params.key?(:target) && !(notifications.persisted? && Directory.id(params[:target]) == notifications.id)
          raise ActiveRecord::RecordNotFound
        end
        notifications
      when *Directory::Change::SETTING_KEYS
        if params.key?(:target) && !(@booking.persisted? && Directory.id(params[:target]) == @booking.id)
          raise ActiveRecord::RecordNotFound
        end
        @booking
      else raise ActiveRecord::RecordNotFound
      end
      range = params[:date_range].to_s.first(60).presence
      filters = { operation: "directory.#{kind}", date_range: range, actor_id: Directory.id(params[:actor_id]) }.compact
      filters[:directory_target] = target.id if target.persisted?
      redirect_to admins_operation_logs_path(filters)
    end
  end
end
