module Admins
  class TakersController < BaseController
    include TakerOperations
    include TakerScheduling
    before_action :authorize_and_load
    rescue_from TakerChange::Denied do
      render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden
    end

    def index
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days

      rows = Taker.live
      if @filters[:q]
        term = "%#{Taker.sanitize_sql_like(@filters[:q])}%"
        rows = rows.where("name ILIKE :term OR nickname ILIKE :term OR phone LIKE :term", term: term)
      end
      rows = rows.where(status: @filters[:status]) if @filters[:status]
      rows = rows.where(user_id: nil) if @filters[:binding] == "unbound"
      rows = rows.where.not(user_id: nil) if @filters[:binding] == "bound"
      if @location
        rows = @filters[:basis] == "main" ? rows.where(area: @location) : rows.merge(Taker.covering(@location))
      end
      rows = rows.where(created_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end
      @pagy, @items = pagy(rows.order(id: :desc).preload(area: :parent), page: @context.fetch(:page, 1).to_i)
      if @pagy.page > @pagy.last
        return redirect_to admins_takers_path(@filters.merge(page: (@pagy.last if @pagy.last > 1)))
      end
      @areas = selected_areas(@items.flat_map(&:area_ids))
    end

    def show
      if user_access.read_orders? && user_access.statistics?
        @responses = Appointments::Dispatch.statistics(user_access.orders, @taker)
      end
      load_public_reviews
      @review = TakerReview.new(@taker, user_access)
      @project_change = TakerProjectChange.new(current_admin, @taker)
      @decision = TakerDecision.new(current_admin, @taker)
      @items = @review.items
      @choices = Skill.available.where.not(id: @items.map(&:skill_id)).group_by(&:kind)
      @areas = @review.areas
      @account = @review.account
      @reviewer = Admin.select(:id, :name, :username).find_by(id: @taker.audit["reviewer_id"]) if @taker.audit["reviewer_id"]
    end

    def change_project
      input = params.expect(project_change: %i[token operation service_id reason])
      TakerProjectChange.new(current_admin, @taker).apply!(input)
      label = TakerChange::PROJECT_ACTIONS.fetch("taker.#{input[:operation]}")
      redirect_to project_path, notice: "已完成#{label}，请核对当前项目条件。", status: :see_other
    rescue TakerProjectChange::Invalid => e
      @project_error, @project_input = e.message, input
      show
      render :show, status: :unprocessable_content
    rescue TakerChange::Conflict, ActiveRecord::ActiveRecordError => e
      message = e.is_a?(TakerChange::Conflict) ? e.message : "项目变更未保存，请重新核对。"
      redirect_to project_path, alert: message, status: :see_other
    end

    def decide
      input = params.expect(personnel_review: %i[token decision verified reason])
      TakerDecision.new(current_admin, @taker).apply!(input)
      action = TakerChange::DECISIONS.fetch("taker.#{input[:decision]}")
      redirect_to admins_taker_path(@taker, @context), notice: "#{action}成功，当前状态为#{@taker.status_label}。", status: :see_other
    rescue TakerDecision::Invalid => e
      @failed_action, @reason = input.values_at(:decision, :reason)
      @issue = e.message
      show
      render :show, status: :unprocessable_content
    rescue TakerChange::Conflict, ActiveRecord::ActiveRecordError => e
      message = e.is_a?(TakerChange::Conflict) ? e.message : "人员状态未保存，请核对后重试。"
      redirect_to admins_taker_path(@taker, @context), alert: message, status: :see_other
    end

    def new
      edit
    end

    def edit
      @token = TakerChange.new(current_admin, @taker).token
      render_form
    end

    def create
      update
    end

    def update
      input = params.expect(taker: [ :token, :area_id, :range_parent, :name, :nickname, :phone, :gender, :note,
        :title, :years, :intro, :tags, area_ids: [] ])
      @token = input[:token]
      @years = input[:years]
      TakerChange.new(current_admin, @taker).save!(input)
      redirect_to admins_taker_path(@taker, @context), notice: "已保存服务人员档案", status: :see_other
    rescue TakerChange::Conflict => e
      flash.now[:alert] = e.message
      @years = nil
      @conflict = true
      render_form(:conflict)
    rescue ActiveRecord::ActiveRecordError => e
      flash.now[:alert] = e.is_a?(ActiveRecord::RecordInvalid) && e.record == @taker ?
        "请检查标出的档案信息" : "档案未保存，请稍后重试"
      render_form(:unprocessable_content)
    end

    private

    # The distribution covers the same reviews as the public score. Links to
    # originals also need the order scope and the order page's review permission.
    def load_public_reviews
      published = Review.published.where(taker_id: @taker.id)
      @rating_counts = published.group(:rating).count
      return unless user_access.coordinate_orders? && @rating_counts.any?

      @review_stars = params[:review_stars].presence_in(%w[1 2 3 4 5])&.to_i
      originals = user_access.orders.appointments.where.not(completed_at: nil)
      rows = published.joins(:order).where(order_id: originals.select(:id))
      rows = rows.where(rating: @review_stars) if @review_stars
      submitted = Arel.sql("#{Review::CONTROL}#>>'{history,-1,at}'")
      @review_pager, rows = paged_list(rows.order(Arel.sql("#{submitted} DESC NULLS LAST"), id: :desc),
        page: params[:review_page].to_s[/\A[1-9]\d{0,8}\z/], page_key: "review_page")
      @public_reviews = rows.pluck(:id, :order_id, "orders.order_no", :rating, submitted)
    end

    def project_path = admins_taker_path(@taker, @context.merge(anchor: "projects"))

    def render_form(status = :ok)
      @areas = selected_areas(@taker.area_ids)
      render :form, status: status
    end

    def selected_areas(ids)
      Area.where(id: ids).preload(parent: :parent).index_by(&:id)
    end

    def authorize_and_load
      raise TakerChange::Denied unless Taker.manage?(current_admin, user_access)

      @taker = if action_name.in?(%w[new create])
        Taker.new
      elsif action_name != "index"
        Taker.live.find(Directory.id(request.path_parameters[:id]))
      end
      @location = Area.find(Directory.id(params[:area_id])) if params[:area_id].present?
      @filters = { q: (params[:q].strip.presence if params[:q].is_a?(String)), status: params[:status].presence_in(Taker::STATUSES.keys.map(&:to_s)),
        binding: params[:binding].presence_in(%w[bound unbound]), area_id: @location&.id,
        basis: params[:basis].presence_in(%w[main]), date_range: params[:date_range].to_s.strip.presence }.compact
      load_origin
      @filters.merge!(@origin)
      @context = @filters.merge(list_page_params)
      load_back_path if @taker
    end

    def load_origin
      @origin = {}
      if (id = Directory.id(params[:from_area]))
        attributes = back_params(:q, :status, :location_id, :page)
        @origin = { from_area: id, back: attributes }
        @area_back = admins_area_path(id, attributes)
      end
    end

    def load_back_path
      @back = [ "返回列表", admins_takers_path(@context) ]
      if @taker.user_id && params[:from_user] == @taker.user_id.to_s
        attributes = user_list_context(params[:back])
        @context = { from_user: @taker.user_id, back: attributes }
        @back = [ "返回用户详情", admins_user_path(@taker.user_id, attributes) ]
      elsif (id = Directory.id(params[:from_log])) && TakerChange.logs(current_admin, user_access).exists?(id: id, target_id: @taker.id)
        attributes = back_params(:operation, :status, :date_range, :from, :to, :page, :actor_id)
        attributes.delete("actor_id") unless user_access.global_admin?
        @context = { from_log: id, back: attributes }
        @back = [ "返回日志详情", admins_operation_log_path(id, attributes) ]
      end
    end

    def back_params(*keys)
      params[:back].is_a?(ActionController::Parameters) ? params[:back].permit(*keys).to_h.compact_blank : {}
    end
  end
end
