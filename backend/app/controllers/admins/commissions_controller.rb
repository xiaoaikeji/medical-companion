module Admins
  class CommissionsController < BaseController
    def index
      return head :forbidden unless user_access.read_commissions?

      @compensations = params[:income] == "compensation"
      @title = @compensations ? "补偿明细" : "佣金明细"
      rows = read_origin(@compensations ? user_access.compensation_orders : user_access.commission_orders)
      if @compensations
        @origin[:income] = "compensation"
        rows = rows.joins("INNER JOIN funds ON funds.order_id = orders.id AND funds.kind = 6 AND funds.user_id::text = orders.details#>>'{cancellation,taker_user_id}'")
      end
      @states = Appointments::CommissionCheck::STATES.except("settled")
      @filters = params.permit(:q, :date_range).to_h.symbolize_keys.compact_blank
      @filters[:q] = @filters[:q].strip.first(100) if @filters[:q]
      @filters[:status] = params[:status] if !@compensations && @states.key?(params[:status])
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
        if @compensations
          rows = rows.where("orders.order_no LIKE :q OR funds.user_id::text IN (:accounts)", q: term, accounts: accounts)
        else
          parents = user_access.orders.appointments.where("order_no LIKE ?", term).select("orders.id::text")
          rows = rows.where("orders.order_no LIKE :q OR details->>'commission_payee_id' IN (:accounts) OR
            details->>'parent_order_id' IN (:parents)", q: term, accounts: accounts, parents: parents)
        end
      end
      date = @compensations ? Fund.arel_table[:created_at] : Order.arel_table[:completed_at]
      rows = rows.where(date.gteq(days.begin.in_time_zone)) if days.begin
      rows = rows.where(date.lt(days.end.tomorrow.in_time_zone)) if days.end
      @pagy, @records = pagy(:offset, rows.order(date.desc, Order.arel_table[:id].desc), limit: 20)
      return redirect_to admins_commissions_path(@base.merge(page: @pagy.last)) if @pagy.page > @pagy.last

      @accounts = user_access.users.where(id: @records.map { |row| @compensations ? row.cancellation["taker_user_id"] : row.details["commission_payee_id"] }).pluck(:id, :user_no).to_h
      @funds = Fund.where(order_id: @records.map(&:id), kind: (@compensations ? Fund::COMPENSATION : Fund::COMMISSION), user_id: @accounts.keys).index_by(&:order_id)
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
        if @compensations
          rows = rows.where("details#>>'{cancellation,taker_user_id}' = ?", @payee.id.to_s)
        else
          rows = rows.where("details->>'commission_payee_id' = ?", @payee.id.to_s)
        end
      elsif params.key?(:taker_id)
        raise ActiveRecord::RecordNotFound unless Taker.manage?(current_admin, user_access)
        @person = Taker.live.find(Directory.id(params[:taker_id]))
        back = params.permit(back: [ :page, :q, :area_id, :status, :basis, :binding, :date_range, :from_area,
          :from_user, :from_log, { back: %i[q status page app_id follow_status history_page location_id operation date_range actor_id] } ])
        @origin = { taker_id: @person.id }.merge(back.to_h.symbolize_keys)
        @return = [ "返回人员详情", admins_taker_path(@person, @origin[:back] || {}) ]
        if @compensations
          rows = rows.where("details#>>'{cancellation,taker_id}' = ?", @person.id.to_s)
        else
          rows = rows.where("details#>>'{commission,taker_id}' = ?", @person.id.to_s)
        end
      end
      rows
    end
  end
end
