module Api
  module MiniProgram
    class FavoritesController < BaseController
      include CatalogAccess
      wrap_parameters false

      def index
        with_catalog_access do
          query = catalog_query!("before_id")
          area = catalog_area!(query["area_id"])
          scope = favorites.where.not(target => nil).order(target => :desc)
          scope = scope.where(Favorite.arel_table[target].lt(query["before_id"])) if query["before_id"]
          size = AccountPagination::PAGE_SIZE
          ids = scope.limit(size + 1).pluck(target)
          page = ids.first(size)
          cards = available(area, page).index_by { |item| item[:id] }
          { area_id: area.id, items: page.map { |id| { id: id, item: cards[id] } },
            next_before_id: (page.last if ids.length > size) }
        end
      end

      def show
        with_catalog_access do
          query = catalog_query!
          status(query["area_id"], catalog_id!(params[:id]))
        end
      end

      def update
        with_catalog_access do
          id = catalog_id!(params[:id])
          raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
          body = JSON.parse(request.raw_post, allow_duplicate_key: false)
          unless body.is_a?(Hash) && body.keys.sort == %w[area_id favorite] &&
              body["area_id"].is_a?(Integer) && [ true, false ].include?(body["favorite"])
            raise InvalidInput
          end
          area_id = catalog_id!(body["area_id"])
          # with_current_user serializes the same buyer across their app bindings.
          # Removal and status never reveal whether the former target still exists.
          if body["favorite"]
            area = catalog_area!(area_id)
            raise ActiveRecord::RecordNotFound unless available(area, [ id ]).any?
            favorites.find_or_create_by!(target => id)
          else
            favorites.where(target => id).delete_all
          end
          status(area_id, id)
        end
      end

      private

      def favorites = Favorite.where(user_id: @user.id)
      def target = request.path_parameters.fetch(:collection) == "people" ? :taker_id : :service_id
      def status(area_id, id) = { area_id: area_id, id: id, favorite: favorites.exists?(target => id) }

      def available(area, ids)
        return [] if ids.empty?
        return Directory::PeopleCatalog.new(area, @user).cards(ids) if target == :taker_id

        Directory::ServiceCatalog.new(area, cover_url: nil).offerings.where(id: ids).order(:id)
          .lock("FOR SHARE NOWAIT").map { |service| Directory::ServiceCatalog.selection(service) }
      end
    end
  end
end
