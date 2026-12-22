module Admins
  class PointAccountsController < BaseController
    rescue_from Points::Mismatch, with: ->(error) { render plain: error.message, status: :conflict }

    def index
      return head :not_found unless Points.enabled?
      rights = Points.access(current_admin, user_access)
      return head :forbidden unless rights.include?(:read) && rights.include?(:accounts)

      @can_adjust = rights.include?(:adjust)
      @filters = { q: user_list_query&.first(100) }.compact
      rows = user_access.users
      rows = rows.matching_identity(@filters[:q], verified_mobile: user_access.mobile?) if @filters[:q]
      @pagy, @users = pagy(rows.order(id: :desc))
      @balances = Points::AccountPage.read(@users.map(&:id))
      @back = @filters.merge(list_page_params).merge(from: "accounts")
    end
  end
end
