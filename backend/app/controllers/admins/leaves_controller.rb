module Admins
  class LeavesController < BaseController
    before_action :authorize_leaves
    before_action :load_leave, except: :index

    def index
      rows = Taker.joins("CROSS JOIN LATERAL jsonb_array_elements(takers.profile#>'{schedule,leaves}') AS request")
        .where("request ? 'items'").select("takers.id, takers.nickname, request AS application")
      rows = rows.where(id: @filters[:taker_id]) if @filters[:taker_id]
      if @filters[:q]
        term = "%#{Taker.sanitize_sql_like(@filters[:q])}%"
        rows = rows.where("takers.nickname ILIKE :term OR request->>'no' LIKE :term", term: term)
      end
      if @filters[:progress] == "orders"
        rows = rows.where("EXISTS (SELECT FROM jsonb_array_elements(request->'items') item WHERE item->>'result' IS NULL)")
      elsif @filters[:progress] == "pending"
        rows = rows.where("request->>'status' = 'pending' AND (request->>'end_at')::timestamptz > ?", Time.current)
      end
      @pagy, @rows = paged_list(rows.order(Arel.sql("request#>>'{history,0,at}' DESC, takers.id DESC, request->>'no' DESC")))
      @context = @filters.merge(page: (@pagy.page if @pagy.page > 1)).compact
    end

    def show
      @items = @leave.fetch("items")
      @orders = user_access.orders.where(id: @items.pluck("id")).index_by(&:id)
      return head :forbidden unless @orders.size == @items.size
      @url = admins_review_leave_path(params[:id], @filters.merge(list_page_params))
    end

    def review
      row_id = Directory.id(params[:order_id])
      return head :bad_request if params.key?(:order_id) && !row_id
      Appointments::Leave.review!(current_admin, person_id: @person.id, no: @leave["no"], version: Directory.id(params[:version]),
        operation: params[:operation], note: params[:review_note], order_id: row_id,
        order_version: Directory.id(params[:order_version]))
      redirect_to return_url, notice: "已记录处理结果", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      redirect_to return_url, alert: error.message, status: :see_other
    end

    private

    def return_url
      context = @filters.merge(list_page_params)
      context[:anchor] = "leave-order-#{Directory.id(params[:order_id])}" if @desk_path && params[:order_id]
      admins_leave_path(params[:id], context)
    end

    def authorize_leaves
      return head :forbidden unless Appointments::Leave.permitted?(user_access)
      if params.key?(:desk) && action_name != "index"
        source = user_app_filter_id&.to_i
        raise ActiveRecord::RecordNotFound if source && !OrderList.app_options(user_access).key?(source)
        query = params.permit(:q)[:q]&.strip&.first(100).presence
        @filters = SharedTasks.filters(params).merge(app_id: source, q: query).compact
        @desk_path = admins_tasks_path(@filters.merge(list_page_params))
        return
      end
      @filters = { progress: params[:progress].presence_in(%w[pending orders]), taker_id: Directory.id(params[:taker_id]),
        q: params.permit(:q)[:q]&.strip&.first(100).presence }.compact
    end

    def load_leave
      id, number = params[:id].split("-", 2)
      @person = Taker.find(Directory.id(id))
      @leave = @person.schedule.fetch("leaves", []).find { |row| row["no"] == number && row["items"] }
      raise ActiveRecord::RecordNotFound unless @leave
    end
  end
end
