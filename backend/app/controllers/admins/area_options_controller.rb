module Admins
  class AreaOptionsController < BaseController
    def index
      return head :forbidden unless user_access.global?

      options(Area.all)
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
