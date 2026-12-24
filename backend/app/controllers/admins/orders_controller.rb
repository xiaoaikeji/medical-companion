module Admins
  class OrdersController < BaseController
    before_action :authorize_orders
    ARRANGEMENTS = { "dispatch" => "待平台派单", "invited" => "待人员接单", "review" => "待客服核实" }.freeze
    STATES = Order::STATES.merge("awaiting_time" => "待补时间").merge(ARRANGEMENTS)
      .merge("accepted" => "人员已接单", "materials" => "材料待办", "overdue" => "补交超时").freeze

    def index
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days

      rows = @scope
      if (q = @filters[:q])
        buyers = user_access.users.matching_identity(q).select(:id)
        rows = rows.where(user_id: buyers).or(rows.where("orders.order_no ILIKE ?", "%#{Order.sanitize_sql_like(q)}%"))
      end
      rows = rows.where(@filters.slice(:app_id)).by_payment(@filters[:payment_status])
      rows = if @filters[:status] == "awaiting_time"
        Appointments::Scheduling.waiting(rows)
      elsif @filters[:status] == "accepted"
        rows.where(status: %w[pending_confirmation scheduled]).where.not(taker_id: nil).where("details#>>'{assignment,status}' = 'accepted'")
      elsif @filters[:status] == "materials"
        Appointments::Materials.waiting(rows)
      elsif @filters[:status] == "overdue"
        Appointments::Materials.waiting(rows).where("(details#>>'{materials,due_at}')::timestamptz <= ?", Time.current)
      elsif ARRANGEMENTS.key?(@filters[:status])
        Appointments::Dispatch.filter(rows, @filters[:status])
      else
        rows.where(@filters.slice(:status))
      end
      rows = rows.where(created_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end
      @pagy, @orders = pagy(rows.order(id: :desc))
      @buyers = buyers_for(@orders.map(&:user_id)).index_by(&:id)
      @waiting_ids = Appointments::Scheduling.waiting(@scope).where(id: @orders.map(&:id)).ids
      @context = @base.merge(page: (@pagy.page if @pagy.page > 1)).compact
    end

    def show
      @order = @scope.find(Directory.id(params[:id]))
      @buyer = buyers_for(@order.user_id).first!
      if (quote = @order.checkout) && quote["choice"] == "card"
        @redemption = PassEntry.where(kind: "use", number: @order.order_no, user_id: @order.user_id,
          pass_card_id: quote.fetch("card_id"), bucket: quote.fetch("bucket"), item: quote.fetch("item"),
          units: quote.fetch("units")).pick(:state)
      end
      @context = @base.merge(list_page_params)
      if @order.status == "coordinating" || @order.coordination.present?
        @history = Log.where(category: "appointment", target_type: "Order", target_id: @order.id,
          action: Appointments::Coordination::ACTIONS.keys.excluding("appointment.record")).order(id: :desc)
        if (id = @order.coordination["taker_id"])
          name = Taker.find_by(id: id)&.nickname || "服务人员"
          @proposed_person = "#{name} · ##{id}"
        end
      end
      prepare_dispatch if @order.assignment["status"] || @order.assignment["handoff"].in?(%w[dispatch review notify])
      prepare_coordination if Appointments::Coordination.open?(@order) && user_access.coordinate_orders?
      if user_access.coordinate_orders? && Appointments::Scheduling.waiting(@scope).exists?(id: @order.id)
        prepare_time
      end
    end

    def materials
      return head :forbidden unless user_access.coordinate_orders?
      order = @scope.find(Directory.id(params[:id]))
      list = params[:list]
      unless list.is_a?(ActionController::Parameters) && list.keys.sort == %w[1 2] &&
          list.values.all? { |value| value.in?(%w[none save view]) } && params[:version].is_a?(String) && params[:version].match?(/\A\d+\z/)
        raise Catalog::Error, "请逐项确认本单所需材料"
      end

      types = Patient::DOCUMENTS.keys
      Appointments::Materials.confirm!(current_admin, order.id, version: params[:version].to_i,
        required: types.reject { |type| list[type.to_s] == "none" }, to_view: types.select { |type| list[type.to_s] == "view" })
      redirect_to admins_order_path(order, @base.merge(list_page_params, anchor: "materials")), notice: "已核定本单材料", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error, ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout => error
      redirect_to admins_order_path(order, @base.merge(list_page_params, anchor: "materials")),
        alert: error.is_a?(Catalog::Error) ? error.message : "订单已变化，请刷新后重新核对", status: :see_other
    end

    def invitation
      return head :forbidden unless user_access.coordinate_orders?
      order = @scope.find(Directory.id(params[:id]))
      version = params[:version].to_i if params[:version].is_a?(String) && params[:version].match?(/\A\d+\z/)
      case params[:operation]
      when "invite"
        Appointments::Dispatch.invite!(current_admin, order.id, version: version, ticket: params[:ticket])
        message = "邀请已建立，待人员接单"
      when "withdraw"
        updated = Appointments::Dispatch.withdraw!(current_admin, order.id, version: version,
          attempt: params[:attempt], reason: params[:reason])
        message = updated.assignment["handoff"] == "review" ? "邀请已撤回，请先与下单人核实安排" : "邀请已撤回，可重新选择人员"
      else return head :bad_request
      end
      redirect_to admins_order_path(order, @base.merge(list_page_params, anchor: "dispatch")), notice: message, status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error, ActiveRecord::RecordNotUnique => error
      redirect_to admins_order_path(order, @base.merge(list_page_params)),
        alert: error.is_a?(Catalog::Error) ? error.message : "派单编号冲突，请重新查询", status: :see_other
    end

    def schedule
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.find(Directory.id(params[:id]))
      version = params[:version].to_i if params[:version].is_a?(String) && params[:version].match?(/\A\d+\z/)
      updated = Appointments::Scheduling.confirm!(current_admin, row.id, version: version, ticket: params[:ticket])
      handoff = Appointments::Settlement::HANDOFFS.fetch(updated.details.dig("assignment", "handoff"))
      redirect_to admins_order_path(row, @base.merge(list_page_params)), notice: "服务时间已确定，#{handoff}", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "schedule")),
        alert: error.message, status: :see_other
    end

    def coordinate
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.find(Directory.id(params[:id]))
      version = params[:version].to_i if params[:version].is_a?(String) && params[:version].match?(/\A\d+\z/)
      case params[:operation]
      when "propose"
        Appointments::Coordination.propose!(current_admin, row.id, version: version, ticket: params[:ticket])
        notice = "方案已保存，待通知下单人。尚未开始答复计时。"
      when "unable"
        Appointments::Coordination.unable!(current_admin, row.id, version: version)
        notice = "协调申请已关闭，无需退款"
      else return head :bad_request
      end
      redirect_to admins_order_path(row, @base.merge(list_page_params)), notice: notice, status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error, ActiveRecord::StaleObjectError => error
      redirect_to admins_order_path(row, @base.merge(list_page_params)),
        alert: error.is_a?(Catalog::Error) ? error.message : "订单已更新，请重新核对", status: :see_other
    end

    private

    def prepare_dispatch
      @dispatch_events = Log.where(target_type: "Order", target_id: @order.id, category: "appointment",
        action: Appointments::Dispatch::HISTORY.keys).order(id: :desc).to_a
      @invited_name = @order.taker&.nickname
      return unless user_access.coordinate_orders?

      @can_withdraw = Appointments::Dispatch.settled?(@order) && @order.active_invitation?(@order.assignment["attempt_no"])
      @can_dispatch = Appointments::Dispatch.manual?(@order)
      return unless @can_dispatch && params[:candidates] == "1"

      @candidates = Appointments::Dispatch.candidates(current_admin, @order.id, version: @order.lock_version)
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      @dispatch_error = error.message
    end

    def prepare_time
      @time_needed = true
      days = Directory.booking.settings["max_days"]
      raise Catalog::Error, "请先在预约设置发布最远可约天数" unless days.is_a?(Integer) && days.positive?
      now = Time.current
      @earliest = Time.zone.at(((now + @order.service.rules.fetch("advance_booking", 0).minutes).to_f / 60).ceil * 60)
      @latest = now.to_date + days
      raise Catalog::Error, "最少提前时间已超出开放日期，请核对预约条件" if @earliest.to_date > @latest
      return unless params.key?(:slot_date) || params.key?(:slot_time)

      date, time = params.values_at(:slot_date, :slot_time)
      unless TakerSchedule.date(date) && time.is_a?(String) && TakerSchedule::TIME.match?(time)
        raise Catalog::Error, "请选择有效日期和开始时间"
      end
      @slot_date, @slot_time = date, time
      return if params[:edit_time] == "1"

      @slot = Appointments::Scheduling.preview(current_admin, @order.id, version: @order.lock_version,
        at: Time.zone.iso8601("#{date}T#{time}:00"))
    rescue Patients::Denied
      head :forbidden
    rescue Appointments::Scheduling::Duplicate => error
      @duplicates = @scope.where(id: error.ids).pluck(:id, :order_no)
      @time_error = error.message
    rescue Catalog::Error => error
      @time_error = error.message
    end

    def prepare_coordination
      plan = @order.coordination
      @due = Appointments::Coordination.deadline(@order)
      @editable = plan["state"] != "agreed" && !(@due && @due <= Time.current)
      return unless @editable
      @minutes = Appointments::Coordination.minutes!
      start = plan["start_at"] ? Time.zone.iso8601(plan["start_at"]) : @order.scheduled_at
      @date = start&.to_date&.iso8601
      @time = start&.strftime("%H:%M")
      return unless params.key?(:plan_date) || params.key?(:plan_time)
      date, time = params.values_at(:plan_date, :plan_time)
      raise Catalog::Error, "请选择有效日期和开始时间" unless TakerSchedule.date(date) && time.is_a?(String) && TakerSchedule::TIME.match?(time)
      @date, @time = date, time
      @start = Time.zone.iso8601("#{date}T#{time}:00")
      @choices = Appointments::Coordination.options(current_admin, @order.id, version: @order.lock_version, at: @start)
    rescue Catalog::Error => error
      @plan_error = error.message
    end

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
        status: params[:status].presence_in(STATES.keys), payment_status: params[:payment_status].presence_in(Order::PAYMENT_LABELS.keys),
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
