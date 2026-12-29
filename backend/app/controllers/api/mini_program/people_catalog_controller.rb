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
          catalog.detail(catalog_id!(params[:id]), query["before_id"])
        end
      end
    end
  end
end
