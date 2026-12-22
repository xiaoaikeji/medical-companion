module Admins
  class MembershipRostersController < BaseController
    def index
      return head :not_found unless Memberships.enabled?
      return head :forbidden unless (%i[read roster] - Memberships.access(current_admin, user_access)).empty?

      @rules = Memberships::Rules.current
      @levels = [ @rules.basic, *@rules.levels ].index_by { |level| level["code"] }
      @filters = { q: user_list_query&.first(100), level: params[:level].presence_in(@levels.keys) }.compact
      users = user_access.users
      users = users.matching_identity(@filters[:q], verified_mobile: user_access.mobile?) if @filters[:q]
      # Select latest qualification first. Filtering events by level before
      # grouping would re-enrol members who already left that level.
      latest = MembershipEvent.where(user_id: users.select(:id)).where.not(qualification: nil)
        .group(:user_id).select("MAX(id)")
      events = MembershipEvent.where(id: latest)
      if @filters[:level]
        events = events.where("qualification ->> 'level' = ?", @filters[:level])
      else
        events = events.where("qualification ->> 'level' <> 'basic'")
      end
      @pagy, @items = pagy(events.order(id: :desc).preload(:user))
      @records = MembershipRecord.where(user_id: @items.map(&:user_id), state: "completed").preload(:refunds).group_by(&:user_id)
      @context = @filters.merge(list_page_params).merge(from: "roster")
    end
  end
end
