module Api
  module MiniProgram
    class PeopleCatalogController < BaseController
      include CatalogAccess
      wrap_parameters false

      def index
        with_catalog_access do
          query = catalog_query!("skill_id", "before_id")
          catalog = Directory::PeopleCatalog.new(catalog_area!(query["area_id"]), @user)
          catalog.list(query["skill_id"], query["before_id"])
        end
      end

      def show
        with_catalog_access do
          query = catalog_query!("before_id")
          catalog = Directory::PeopleCatalog.new(catalog_area!(query["area_id"]), @user)
          catalog.detail(catalog_id!(params[:id]), query["before_id"], app: @app)
        end
      end

      # Read a single current image in memory. Do not mint reusable URLs.
      def review_photo
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["Last-Modified"] = Time.current.httpdate
        with_catalog_access do
          raise InvalidInput unless request.media_type == "application/json" && request.query_string.empty?
          body = JSON.parse(request.raw_post, allow_duplicate_key: false)
          raise InvalidInput unless body.is_a?(Hash) && body.keys.sort == %w[area_id position version] &&
            body.values.all? { |value| value.is_a?(Integer) && catalog_id!(value) }
          catalog = Directory::PeopleCatalog.new(catalog_area!(body["area_id"]), @user)
          result = catalog.review_photo(catalog_id!(request.path_parameters[:id]), catalog_id!(request.path_parameters[:review_id]),
            app: @app, version: body["version"], position: body["position"])
          ActiveSupport::JSON.encode(result)
        end
      end
    end
  end
end
