module Admins
  class OrdersController < BaseController
    before_action :authorize_orders

    def index
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days

      rows = @scope
      if (q = @filters[:q])
        buyers = user_access.users.matching_identity(q).select(:id)
        rows = rows.where(user_id: buyers).or(rows.where("orders.order_no ILIKE ?", "%#{Order.sanitize_sql_like(q)}%"))
      end
      rows = rows.where(@filters.slice(:status, :payment_status, :app_id))
      rows = rows.where(created_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end
      @pagy, @orders = pagy(rows.order(id: :desc))
      @buyers = buyers_for(@orders.map(&:user_id)).index_by(&:id)
      @context = @base.merge(page: (@pagy.page if @pagy.page > 1)).compact
    end

    def show
      @order = @scope.find(Directory.id(params[:id]))
      @buyer = buyers_for(@order.user_id).first!
      @context = @base.merge(list_page_params)
    end

    private

    def authorize_orders
      return head :forbidden unless user_access.read_orders?

      @scope = user_access.orders
      @origin = {}
      restrict_origin if params.key?(:owner) || params.key?(:patient)
      apps = user_access.apps.wechat_mini_programs.order(:id).select(:id, :nickname).to_a
      counts = apps.map(&:nickname).tally
      @apps = apps.to_h do |app|
        name = app.nickname.presence || "微信小程序"
        name = "#{name} · ##{app.id}" if app.nickname.blank? || counts[name].to_i > 1
        [ app.id, name ]
      end
      source = user_app_filter_id&.to_i
      raise ActiveRecord::RecordNotFound if source && !@apps.key?(source)

      @filters = { q: params.permit(:q)[:q]&.strip&.first(100).presence,
        status: params[:status].presence_in(Order::STATES.keys), payment_status: params[:payment_status].presence_in(Order::PAYMENTS.keys),
        app_id: source, date_range: params.permit(:date_range)[:date_range].presence }.compact
      @base = @origin.merge(@filters)
    end

    def buyers_for(ids) = user_access.users.where(id: ids).select(:id, :user_no, :platform, :nickname)

    def restrict_origin
      @owner = buyers_for(Directory.id(params[:owner])).first!
      @scope = @scope.where(user_id: @owner.id)
      back = user_list_context(params[:back])
      @origin = { owner: @owner.id, back: back }.compact_blank
      @return = [ "返回用户详情", admins_user_path(@owner, back) ]
      return unless params.key?(:patient)

      @profile = Patient.for_admin.where(user: @owner).find(Directory.id(params[:patient]))
      @scope = @scope.where(patient_id: @profile.id)
      context = { back: back, document: params[:document].presence_in(%w[id insurance]),
        page: Directory.id(params[:profile_page]) }.compact_blank
      if params[:from_log]
        log = Log.operations_visible_to(current_admin, access: user_access).where(category: "patients",
          target_type: "Patient", target_id: @profile.id).find(Directory.id(params[:from_log]))
        filters = params.permit(back: %i[operation status page actor_id date_range from to])[:back]
        context = { from_log: log.id, back: filters }.compact_blank
      end
      if params[:preset].present? && Catalog.access(current_admin, "service", user_access).include?(:read)
        context[:service_id] = Service.supplying.where(id: Directory.id(params[:preset])).pick(:id)
      end
      @origin = context.except(:page, :service_id).merge(owner: @owner.id, patient: @profile.id,
        profile_page: context[:page], preset: context[:service_id]).compact_blank
      @return = [ "返回家庭档案详情", admins_user_patient_path(@owner, @profile, context) ]
    end
  end
end
