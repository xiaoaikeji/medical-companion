module Admins
  class AreaOptionsController < BaseController
    def index
      return head :forbidden unless directory_readable?

      return options(Area.all) unless params.key?(:below)
      return head :forbidden unless Taker.manage?(current_admin, user_access)

      root = Area.find(Directory.id(params[:below]))
      options(Area.where(id: Area.subtree_ids(root) - [ root.id ]))
    end

    def opened
      return head :forbidden unless Directory::Change.manage?(user_access, current_admin)

      options(Area.opened)
    end

    private

    def options(scope)
      query = params[:q].to_s.strip.first(100)
      rows = scope.matching(query).order(:src_id, :id).limit(40).preload(parent: :parent)
      render json: rows.map { |area| { value: area.id.to_s, text: area.full_path, code: area.src_id } }
    end
  end
end
