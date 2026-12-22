module Admins
  class PointFlowsController < BaseController
    def index
      return head :not_found unless Points.enabled?
      rights = Points.access(current_admin, user_access)
      return head :forbidden unless rights.include?(:read) && rights.include?(:flows)

      @apps = user_access.apps.order(:id).to_a
      @names = mini_program_names
      app_id = user_app_filter_id
      app = @apps.find { |a| a.id.to_s == app_id } if app_id
      raise ActiveRecord::RecordNotFound if params[:app_id].present? && !app
      @filters = { q: user_list_query&.first(100), kind: params[:kind].presence_in(Points::KINDS.keys),
        app_id: app&.id, date_range: params.permit(:date_range)[:date_range].presence }.compact
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days

      rows = PointOperation.where(user_id: user_access.users.select(:id))
      if (term = @filters[:q])
        users = user_access.users.matching_identity(term, verified_mobile: user_access.mobile?)
        visible = rows.where(appid: nil)
        visible = visible.or(rows.where([ :platform, :appid ] => @names.keys)) if @names.any?
        rows = rows.where(user_id: users.select(:id)).or(visible.where.not(source: %w[admin expiry]).where("number ILIKE ?", "%#{PointOperation.sanitize_sql_like(term)}%"))
      end
      rows = rows.where(kind: @filters[:kind]) if @filters[:kind]
      rows = rows.where(platform: app.provider, appid: app.appid) if app
      rows = rows.where(created_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end
      @pagy, @operations = pagy(rows.order(id: :desc).preload(:user, :entries))
      @settlements = PointOperation.where(reference_id: @operations.map(&:id), kind: %w[release spend]).index_by(&:reference_id)
      @back = @filters.merge(list_page_params).merge(from: "flows")
    end

    private

    def mini_program_names
      counts = @apps.map(&:nickname).tally
      @apps.to_h do |app|
        name = app.nickname.presence || "#{App::PROVIDERS[app.provider]}应用 ##{app.id}"
        name = "#{name} · ##{app.id}" if counts[name].to_i > 1
        [ [ app.provider, app.appid ], name ]
      end
    end
  end
end
