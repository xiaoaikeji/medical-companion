module Admins
  class PointsController < BaseController
    before_action :load_account
    rescue_from Points::Denied, with: :access_denied
    rescue_from Points::Mismatch, with: ->(error) { render plain: error.message, status: :conflict }
    rescue_from Points::Conflict, with: :conflict

    def index
      @book = Points::Book.read(@user)
      @recent = @book.operations[flash[:point_operation_id]]
      @can_adjust = @user.status != "cancelled" && Points.allowed?(current_admin, user_access, :adjust, @user)
      @can_correct = @user.status != "cancelled" && Points.allowed?(current_admin, user_access, :correct, @user)
      # Page only through the verified snapshot, even if a later operation has just committed.
      rows = PointOperation.where(user_id: @user.id, id: ..(@book.operations.keys.last || 0))
      @origins = point_origins
      # A hold and its outcome can be on different pages or hidden by the type filter.
      @settlements = @book.operations.each_value.select { |op| op.kind.in?(%w[spend release]) }.index_by(&:reference_id)
      rows = rows.where(id: @filters[:operation]) if @filters[:operation]
      rows = rows.where(appid: @filters[:origin]) if @filters[:origin]
      rows = rows.where(kind: @filters[:kind]) if @filters[:kind]
      if @filters[:number]
        value = @filters[:number].strip.first(100)
        visible_rows = rows.where(appid: nil).or(rows.where(appid: @origins.keys))
        matches = visible_rows.where(number: value)
        matches = matches.or(rows.where(id: value)) if value.match?(/\A[1-9]\d{0,17}\z/)
        rows = matches
      end
      @pagy, ids = pagy(rows.order(id: :desc).select(:id))
      @operations = @book.operations.values_at(*ids.map(&:id))
      returns = @operations.select { |op| op.kind == "return" && op.order_id && Appointments::BenefitRequest::NUMBER.match?(op.number) }
      if returns.any? && user_access.coordinate_orders?
        @return_orders = user_access.orders.appointments.where(user_id: @user.id, id: returns.map(&:order_id),
          payment_status: "covered", status: "completed").index_by(&:id)
      end
    end

    def new
      raise Points::Conflict, "请从#{Points.label}明细选择原操作" if params.key?(:correction_id)

      @book = Points::Book.read(@user)
      @adjustment = Points::Adjustment.new(direction: "manual_add")
      @form_token = sign({ key: SecureRandom.uuid, revision: revision }, :edit)
    end

    def correct
      @book = Points::Book.read(@user)
      id = params[:id].to_i if params[:id].match?(/\A[1-9]\d{0,18}\z/)
      attributes = Points::Correction.new(@book, id).attributes
      @adjustment = Points::Adjustment.new(attributes)
      @form_token = sign(attributes.merge(key: SecureRandom.uuid, revision: revision), :edit)
      render :new
    end

    def preview
      @form_token = params[:form_token]
      data = verify(@form_token, :edit)
      return access_denied unless Points.allowed?(current_admin, user_access, data[:correction_id] ? :correct : :adjust, @user)
      @book = Points::Book.read(@user)
      @adjustment = Points::Adjustment.new(preview_attributes(data))
      raise Points::Conflict unless data[:revision] == revision
      return render :new, status: :unprocessable_content unless @adjustment.check(@book)

      @confirm_token = sign(data.merge(@adjustment.attributes), :confirm)
      render :new
    end

    def create
      data = verify(params[:confirm_token], :confirm)
      raise Points::Conflict if params.key?(:adjustment) || params.key?(:correction_id)

      op = Points::Ledger.new(@user).adjust!(actor: current_admin, **data)
      flash[:point_operation_id] = op.id
      action = data[:correction_id] ? "纠正" : "调整"
      redirect_to admins_user_points_path(@user, @context), notice: "#{action}已入账，操作 ##{op.id}", status: :see_other
    rescue ActiveRecord::RecordNotSaved, ActiveRecord::StatementInvalid, ActiveRecord::RecordInvalid
      @book = Points::Book.read(@user)
      return conflict(Points::Conflict.new) unless data && data[:revision] == revision

      @adjustment = Points::Adjustment.new(data.slice(:amount, :direction, :remark, :correction_id))
      @confirm_token = params[:confirm_token]
      flash.now[:alert] = "保存失败，请核对后重试原操作"
      render :new, status: :unprocessable_content
    rescue Points::Denied, Points::Mismatch
      raise
    rescue Points::Error => error
      conflict(error, data&.dig(:correction_id))
    end

    private

    def point_origins
      ids = @book.operations.each_value.filter_map(&:appid).uniq.sort
      names = user_access.apps.where(provider: @user.platform, appid: ids).pluck(:appid, :nickname).to_h
      ids &= names.keys
      fallback = "#{App::PROVIDERS.fetch(@user.platform)}小程序"
      labels = ids.to_h do |id|
        name = names[id].to_s.strip
        [ id, name.blank? || name == id ? fallback : name ]
      end
      # Keep duplicate names distinguishable without making staff read an AppID.
      counts = labels.values.tally
      seen = Hash.new(0)
      labels.transform_values do |name|
        seen[name] += 1
        counts[name] > 1 ? "#{name}（#{seen[name]}）" : name
      end
    end

    def preview_attributes(data)
      input = params.require(:adjustment)
      raise ActionController::BadRequest unless input.is_a?(ActionController::Parameters)
      if params.key?(:correction_id) || input.key?(:correction_id)
        raise Points::Conflict, "请从#{Points.label}明细选择原操作"
      end
      return input.permit(:direction, :amount, :remark) unless data[:correction_id]

      if input.key?(:direction) || input.key?(:amount)
        raise Points::Conflict, "纠正方向和数量由原操作确定，不能修改"
      end
      data.slice(:direction, :amount, :correction_id).merge(remark: input.permit(:remark)[:remark])
    end

    def access_denied
      render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden
    end

    def load_account
      return head :not_found unless Points.enabled?

      @user = user_access.users.find_by(id: params[:user_id])
      unless @user
        return head :not_found unless request.negotiate_mime([ Mime[:html] ])

        return render template: "admins/shared/_list_empty", status: :not_found, formats: [ :html ],
          locals: { icon: :wallet, role: "alert", title: "无法访问#{Points.label}账户", description: "用户不存在或不在当前授权范围内，请重新核对。" }
      end
      return access_denied if @user.status == "cancelled" && action_name != "index"
      action = { "new" => :adjust, "correct" => :correct }.fetch(action_name, :read)
      if action_name.in?(%w[create preview]) && !Points.access(current_admin, user_access).intersect?(%i[adjust correct])
        return access_denied
      end
      return access_denied unless Points.allowed?(current_admin, user_access, action, @user)
      return head :not_acceptable unless request.negotiate_mime([ Mime[:html] ])

      @back = user_list_context(params[:back])
      if params[:back].is_a?(ActionController::Parameters) && (from = params.dig(:back, :from).presence_in(%w[accounts flows])) && Points.access(current_admin, user_access).include?(from.to_sym)
        @back = @back.slice("q", "page", "app_id").merge("from" => from)
        if from == "flows"
          @back.merge!(params[:back].permit(:kind, :date_range).to_h.compact_blank)
        end
      end
      @filters = params.permit(:origin, :kind, :number, :operation).to_h.compact_blank
      @filters.delete(:operation) unless @filters[:operation].to_s.match?(/\A[1-9]\d{0,18}\z/)
      @filters.delete(:kind) unless Points::KINDS.key?(@filters[:kind])
      @filters.delete(:number) unless @filters[:number].is_a?(String) && @filters[:number].size <= 100
      if (origin = @filters[:origin])
        visible = user_access.apps.where(provider: @user.platform).select(:appid)
        @filters.delete(:origin) unless origin.is_a?(String) && PointOperation.where(user: @user, appid: visible).exists?(appid: origin)
      end
      @context = @filters.merge(list_page_params).merge(back: @back)
    end

    def revision = @book.revision(Points::Settings.current)
    def verifier = Rails.application.message_verifier(:point_adjustment)
    def purpose(step) = "points/#{step}/#{current_admin.id}/#{@user.id}"
    def sign(data, step) = verifier.generate(data, purpose: purpose(step), expires_in: 15.minutes)

    def verify(token, step)
      data = verifier.verified(token, purpose: purpose(step)) if token.is_a?(String)
      raise Points::Conflict unless data.is_a?(Hash)

      data.symbolize_keys
    end

    def conflict(error, correction_id = @adjustment&.correction_id)
      @book = Points::Book.read(@user)
      @retry_path = if correction_id
        correct_admins_user_point_path(@user, correction_id, @context) if Points::Correction.new(@book, correction_id).unavailable_reason.nil?
      elsif !params.key?(:correction_id) && action_name != "correct"
        new_admins_user_point_path(@user, @context)
      end
      @conflict = Points::Correction.new(@book, correction_id).unavailable_reason if correction_id
      @conflict ||= error.message.presence unless error.message == error.class.name
      @conflict ||= "信息已变化或确认已过期，请返回明细重新核对"
      render :new, status: :conflict
    end
  end
end
