module Admins
  class CommissionsController < BaseController
    def index
      return head :forbidden unless user_access.read_commissions?

      rows = read_origin(user_access.commission_orders)
      @states = Appointments::CommissionCheck::STATES.except("settled")
      @filters = params.permit(:q, :date_range).to_h.symbolize_keys.compact_blank
      @filters[:q] = @filters[:q].strip.first(100) if @filters[:q]
      @filters[:status] = params[:status] if @states.key?(params[:status])
      apps = user_access.apps.wechat_mini_programs.order(:id).pluck(:id, :nickname)
      counts = apps.map(&:last).tally
      @apps = apps.to_h do |id, title|
        name = title.presence || "微信小程序"
        [ id, title.blank? || counts[title] > 1 ? "#{name} · ##{id}" : name ]
      end
      if (source = user_app_filter_id)
        raise ActiveRecord::RecordNotFound unless @apps.key?(source.to_i)
        @filters[:app_id] = source.to_i
        rows = rows.where(app_id: source)
      end
      @base = @origin.merge(@filters)
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days

      if (state = @filters[:status])
        rows = rows.where("details#>>'{commission,status}' IN (?)", state == "paid" ? %w[paid settled] : [ state ])
      end
      if (query = @filters[:q])
        term = "%#{Order.sanitize_sql_like(query)}%"
        accounts = user_access.users.where("user_no LIKE ?", term).select("users.id::text")
        parents = user_access.orders.appointments.where("order_no LIKE ?", term).select("orders.id::text")
        rows = rows.where("orders.order_no LIKE :q OR details->>'commission_payee_id' IN (:accounts) OR
          details->>'parent_order_id' IN (:parents)", q: term, accounts: accounts, parents: parents)
      end
      rows = rows.where(completed_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(completed_at: ...days.end.tomorrow.in_time_zone) if days.end
      @pagy, @records = pagy(:offset, rows.order(completed_at: :desc, id: :desc), limit: 20)
      return redirect_to admins_commissions_path(@base.merge(page: @pagy.last)) if @pagy.page > @pagy.last

      @accounts = user_access.users.where(id: @records.map { |row| row.details["commission_payee_id"] }).pluck(:id, :user_no).to_h
      @funds = Fund.where(order_id: @records.map(&:id), kind: Fund::COMMISSION, user_id: @accounts.keys).index_by(&:order_id)
      @parents = user_access.orders.appointments.where(id: @records.filter_map(&:parent_order_id)).index_by(&:id)
    end

    private

    def read_origin(rows)
      @origin = {}
      if params.key?(:payee_id)
        raise ActiveRecord::RecordNotFound if params.key?(:taker_id)
        @payee = user_access.users.find(Directory.id(params[:payee_id]))
        back = user_list_context(params[:back])
        @origin = { payee_id: @payee.id, back: back }
        @return = [ "返回用户详情", admins_user_path(@payee, back) ]
        rows = rows.where("details->>'commission_payee_id' = ?", @payee.id.to_s)
      elsif params.key?(:taker_id)
        raise ActiveRecord::RecordNotFound unless Taker.manage?(current_admin, user_access)
        @person = Taker.live.find(Directory.id(params[:taker_id]))
        back = params.permit(back: [ :page, :q, :area_id, :status, :basis, :binding, :date_range, :from_area,
          :from_user, :from_log, { back: %i[q status page app_id follow_status history_page location_id operation date_range actor_id] } ])
        @origin = { taker_id: @person.id }.merge(back.to_h.symbolize_keys)
        @return = [ "返回人员详情", admins_taker_path(@person, @origin[:back] || {}) ]
        rows = rows.where("details#>>'{commission,taker_id}' = ?", @person.id.to_s)
      end
      rows
    end
  end
end
