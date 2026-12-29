module Api
  module MiniProgram
    # Reading a catalog entry does not mean the detail was shown. Only a
    # separate acknowledgment from the active page can create a view.
    class CatalogViewsController < BaseController
      include CatalogAccess
      wrap_parameters false

      class Unrecorded < StandardError; end

      def create
        with_catalog_access do
          body = input!
          area = catalog_area!(catalog_id!(body["area_id"]))
          id = catalog_id!(request.path_parameters.fetch(:id))
          target, action = visible_target(area, id)
          record!(target, action, body["event_id"])
          { recorded: true }
        end
      rescue Unrecorded
        head :service_unavailable
      end

      private

      def input!
        raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
        body = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidInput unless body.is_a?(Hash) && body.keys.sort == %w[area_id event_id] &&
          body["area_id"].is_a?(Integer) && body["event_id"].is_a?(String) &&
          body["event_id"].match?(/\Aview_[a-z0-9]{20,48}\z/)
        body
      end

      def visible_target(area, id)
        if request.path_parameters.fetch(:collection) == "people"
          raise ActiveRecord::RecordNotFound unless Directory::PeopleCatalog.new(area, @user).cards([ id ]).any?
          [ Taker.select(:id).find(id), "taker.view" ]
        else
          row = Directory::ServiceCatalog.new(area, cover_url: nil).offerings.lock("FOR SHARE NOWAIT").find(id)
          [ row, "service.view" ]
        end
      end

      def record!(target, action, event_id)
        # with_catalog_access already holds the user lock across app bindings.
        return if Log.exists?(actor_type: "User", actor_id: @user.id, action: action,
          target_type: target.class.name, target_id: target.id, correlation_id: event_id)
        Log.record!(action: action, category: "mini_program", source: "user", actor: @user, target: target, correlation_id: event_id)
      rescue StandardError => error
        Rails.logger.warn("浏览记录暂不可用 #{error.class.name}")
        raise Unrecorded
      end
    end
  end
end
