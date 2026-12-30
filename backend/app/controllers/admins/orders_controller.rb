module Admins
  class OrdersController < BaseController
    before_action :authorize_orders

    def index
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days

      rows = OrderList.follow_up(@scope.appointments, @filters[:follow_up])
      rows = OrderList.complaint(rows, @filters[:complaint])
      reviews = OrderList.review_matches(@filters[:review])
      rows = rows.where(id: reviews.select(:order_id)) if reviews
      rows = OrderList.completion(rows, @filters[:completion])
      rows = OrderList.arrival(rows, @filters[:arrival])
      rows = OrderList.cancellation(rows, @filters[:cancellation])
      rows = OrderList.overtime(rows, @scope, @filters[:extra])
      if (q = @filters[:q])
        buyers = user_access.users.matching_identity(q).select(:id)
        supplements = @scope.supplements.where("order_no ILIKE ?", "%#{Order.sanitize_sql_like(q)}%")
        matching = OrderList.by_segment(rows, supplements)
        if user_access.coordinate_orders? && BusinessNumber::FORMAT.match?(q)
          matching = matching.or(rows.where("jsonb_exists(orders.details->'complaints', ?)", q))
        end
        rows = rows.where(user_id: buyers).or(rows.where("orders.order_no ILIKE ?", "%#{Order.sanitize_sql_like(q)}%")).or(matching)
      end
      rows = rows.where(@filters.slice(:app_id)).by_payment(@filters[:payment_status])
      now = Time.current
      rows = OrderList.filter(rows, status: @filters[:status], material: @filters[:material], now: now)
      if @filters[:focus]
        rows = DashboardOrders.new(user_access, now).filter(rows, @filters[:focus])
      end
      rows = rows.where(created_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end
      @pagy, @orders = paged_list(rows.order(id: :desc))
      @review_links = reviews.where(order_id: @orders.map(&:id)).group(:order_id).minimum(:id) if reviews
      @segments = @scope.for_parents(@orders.map(&:id)).order(:id).group_by(&:parent_order_id)
      @buyers = buyers_for(@orders.map(&:user_id)).index_by(&:id)
      @context = @base.merge(page: (@pagy.page if @pagy.page > 1)).compact
    end

    def show
      @order = OrderList.filter(@scope.where(id: Directory.id(params[:id])), status: nil, material: nil).take!
      if @order.supplement?
        original = @scope.appointments.find_by!(id: @order.parent_order_id, user_id: @order.user_id, app_id: @order.app_id)
        return redirect_to admins_order_path(original, @base.merge(list_page_params, anchor: "extra-#{@order.id}"))
      end
      @ledger = Appointments::OvertimeLedger.new(@order, @scope.for_parents(@order.id)
        .where(user_id: @order.user_id, app_id: @order.app_id, patient_id: @order.patient_id).order(:id).to_a)
      @buyer = buyers_for(@order.user_id).first!
      if user_access.coordinate_orders? && @order.completed_at
        response.headers["Cache-Control"] = "private, no-store"
        @reviews = Review.where(order_id: @order.id).includes(:taker).order(:direction)
      end
      if user_access.coordinate_orders?
        @buyer_notice_tasks = BuyerNoticeTasks.new(user_access).rows(order_id: @order.id).order(:opened_at).to_a
        rows = [ @order, *@ledger.rows ].select { |r| r.details["commission"].is_a?(Hash) }
        @commission_funds = Fund.where(kind: Fund::COMMISSION, order_id: rows.map(&:id)).index_by(&:order_id)
        @finance_ids = user_access.commission_orders.where(id: rows.map(&:id)).ids if user_access.read_commissions?
      end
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
      prepare_change if user_access.coordinate_orders?
      if user_access.coordinate_orders?
        prepare_service_review
        prepare_extra_review unless @review_number
        prepare_benefit_review unless @review_number || @extra_number
        prepare_pass_return unless @review_number || @extra_number || @benefit_number
      end
      prepare_refund if user_access.coordinate_orders? && @order.cancellation_request&.dig("status") == "requested"
      prepare_coordination if Appointments::Coordination.open?(@order) && user_access.coordinate_orders?
      if user_access.coordinate_orders? && Appointments::Scheduling.waiting(@scope).exists?(id: @order.id)
        prepare_time
      end
    end

    def review_case
      return head :forbidden unless user_access.coordinate_orders?
      input = params.expect(review_case: %i[id version order_version step checked contact result no original_version basis reply privacy])
      return head :bad_request unless %i[id order_version version].all? { |key| Directory.id(input[key]) }
      row = @scope.appointments.find(Directory.id(params[:id]))
      anchor = "review-#{input[:id]}"
      if @desk_path
        if input[:step].in?(%w[contact finish])
          anchor = "low-#{input[:id]}"
        elsif BusinessNumber::FORMAT.match?(input[:no].to_s)
          anchor = "appeal-#{input[:no]}"
        end
      end
      location = admins_order_path(row, @base.merge(list_page_params, anchor: anchor))
      Appointments::ReviewCases.handle!(current_admin, row.id, review_id: input[:id], version: input[:version].to_i,
        order_version: input[:order_version].to_i, step: input[:step], checked: input[:checked], contact: input[:contact],
        result: input[:result], no: input[:no], original_version: Directory.id(input[:original_version]),
        basis: input[:basis], reply: input[:reply], privacy: input[:privacy])
      redirect_to location, notice: "办理记录已保存", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      return redirect_to location, alert: error.message, status: :see_other if row.reload.lock_version.to_s != input[:order_version]
      @case_input = input
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "办理中，请核对最新进度", status: :see_other
    end

    def review_evidence
      response.headers["Cache-Control"] = "private, no-store"
      return head :forbidden unless user_access.coordinate_orders? && params[:mode].in?(%w[view download])
      row = @scope.appointments.find(Directory.id(params[:id]))
      type, data = Appointments::ReviewAppeal.staff_photo(current_admin, row.id, review_id: params[:review_id],
        no: params[:no], kind: params[:kind], attachment_id: Directory.id(params[:attachment_id]))
      send_data data, type: type, disposition: params[:mode] == "download" ? "attachment" : "inline",
        filename: "proof.#{MediaUpload::IMAGES.key(type)}"
    rescue Patients::Denied, MediaUpload::Invalid, ActiveRecord::RecordNotFound
      head :not_found
    end

    def review_visibility
      return head :forbidden unless user_access.coordinate_orders?
      input = params.expect(review_visibility: %i[id order_version version step reason checked])
      return head :bad_request unless %i[id order_version version].all? { |k| Directory.id(input[k]) }
      row = @scope.appointments.find(Directory.id(params[:id]))
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "review-#{input[:id]}"))
      Appointments::Reviews.moderate!(current_admin, row.id, review_id: input[:id], version: input[:version].to_i,
        order_version: input[:order_version].to_i, step: input[:step], reason: input[:reason], checked: input[:checked])
      redirect_to location, notice: "评价状态已更新", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      redirect_to location, alert: error.message, status: :see_other
    end

    def review_photo
      response.headers["Cache-Control"] = "private, no-store"
      return head :forbidden unless user_access.coordinate_orders? && params[:mode].in?(%w[view download])
      row = @scope.appointments.find(Directory.id(params[:id]))
      type, data = Appointments::Reviews.staff_photo(current_admin, row.id, review_id: params[:review_id],
        version: Directory.id(params[:version]), attachment_id: Directory.id(params[:attachment_id]))
      send_data data, type: type, disposition: params[:mode] == "download" ? "attachment" : "inline",
        filename: "review.#{MediaUpload::IMAGES.key(type)}"
    rescue Patients::Denied, MediaUpload::Invalid, ActiveRecord::RecordNotFound
      head :not_found
    end

    def complaint_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:complaint_review)
      fields = %w[no order_version version step checked reply internal_note next_step refund_no]
      return head :bad_request unless input.is_a?(ActionController::Parameters) && (input.keys - fields).empty? &&
        input.values.all? { |v| v.is_a?(String) } && BusinessNumber::FORMAT.match?(input[:no].to_s) &&
        %i[version order_version].all? { |key| input[key]&.match?(/\A\d{1,18}\z/) }
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "complaint-#{input[:no]}"))
      Appointments::Complaint.handle!(current_admin, row.id, no: input[:no], version: input[:version].to_i,
        order_version: input[:order_version].to_i, step: input[:step], reply: input[:reply], next_step: input[:next_step],
        internal_note: input[:internal_note], refund_no: input[:refund_no], checked: input[:checked])
      redirect_to location, notice: "投诉记录已更新", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      return redirect_to location, alert: error.message, status: :see_other if row.reload.lock_version.to_s != input[:order_version]
      @complaint_input = input
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "办理中，请核对最新进度", status: :see_other
    end

    def complaint_photo
      response.headers["Cache-Control"] = "private, no-store"
      return head :forbidden unless user_access.coordinate_orders? && params[:mode].in?(%w[view download])
      download = params[:mode] == "download"
      type, data = Appointments::Complaint.staff_photo(current_admin, params[:id], no: params[:no],
        attachment_id: params[:attachment_id], download: download)
      send_data data, type: type, disposition: download ? "attachment" : "inline", filename: "proof.#{MediaUpload::IMAGES.key(type)}"
    rescue Patients::Denied, MediaUpload::Invalid, ActiveRecord::RecordNotFound
      head :not_found
    end

    def compensation_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:compensation_review)
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - %w[version decision amount reason checked]).empty? && input.values.all? { |v| v.is_a?(String) } &&
        input[:version]&.match?(/\A\d{1,18}\z/)
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "compensation"))
      if input[:decision] == "refund"
        return head :bad_request if input.key?(:amount) || input.key?(:reason)
        Appointments::CompensationReview.confirm_refund!(current_admin, row.id, version: input[:version].to_i, checked: input[:checked])
        message = "已核实原单全退，补偿另行办理"
      else
        @compensation_input = input
        decision = Appointments::CompensationReview.call(current_admin, row.id, version: input[:version].to_i,
          decision: input[:decision], amount: input[:amount], reason: input[:reason], checked: input[:checked])
        message = decision == "approved" ? "已核准补偿，款项已计入原收款账号" : "已驳回补偿申请"
      end
      redirect_to location, notice: message, status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "办理中，请核对最新进度", status: :see_other
    end

    def compensation_photo
      response.headers["Cache-Control"] = "private, no-store"
      return head :forbidden unless user_access.coordinate_orders? && params[:mode].in?(%w[view download])
      download = params[:mode] == "download"
      type, data = Appointments::Compensation.staff_photo(current_admin, params[:id], attachment_id: params[:attachment_id], download: download)
      send_data data, type: type, disposition: download ? "attachment" : "inline", filename: "proof.#{MediaUpload::IMAGES.key(type)}"
    rescue Patients::Denied, MediaUpload::Invalid, ActiveRecord::RecordNotFound
      head :not_found
    end

    def recovery_review
      return head :forbidden unless user_access.coordinate_orders?
      parent = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:recovery_review)
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - %w[row_id version decision amount reference reason checked]).empty? &&
        input.values.all? { |value| value.is_a?(String) } && input[:version]&.match?(/\A\d{1,18}\z/)
      @recovery_id = Directory.id(input[:row_id])
      @recovery_input = input
      location = admins_order_path(parent, @base.merge(list_page_params, anchor: "recovery-#{@recovery_id}"))
      result = Appointments::CommissionRecovery.call(current_admin, parent.id, row_id: @recovery_id, version: input[:version].to_i,
        action: input[:decision], reference: input[:reference], amount: input[:amount], reason: input[:reason], checked: input[:checked])
      message = case input[:decision]
      when "approved" then "已核准，本单实扣 #{Yuan.format(result[:deducted])}，待追回 #{Yuan.format(result[:pending])}"
      when "corrected" then "已记录冲正并重新核对本账号待扣款项"
      when "rejected" then "已退回提议，未扣款"
      else "依据已提交，待运营或超管核准，未扣款"
      end
      redirect_to location, notice: message, status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked, ActiveRecord::RecordNotUnique
      redirect_to location, alert: "本笔办理中，请核对最新记录", status: :see_other
    end

    def commission_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:commission_review)
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - %w[row_id version row_version decision amount reason checked]).empty? &&
        input.values.all? { |value| value.is_a?(String) } &&
        %w[version row_version].all? { |key| input[key]&.match?(/\A\d{1,18}\z/) }
      @commission_input = input
      @commission_id = Directory.id(input[:row_id])
      anchor = row.id == @commission_id ? "completion" : "extra-#{@commission_id}"
      location = admins_order_path(row, @base.merge(list_page_params, anchor: anchor))
      Appointments::CommissionReview.call(current_admin, row.id, row_id: @commission_id, version: input[:version].to_i,
        row_version: input[:row_version].to_i, decision: input[:decision], amount: input[:amount],
        reason: input[:reason], checked: input[:checked])
      redirect_to location, notice: "已记录本笔复核结果，未变动余额", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "原单已更新，请核对最新进度", status: :see_other
    end

    def pass_return
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:pass_return)
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - %w[number decision ticket choice review_note]).empty? && input.values.all? { |v| v.is_a?(String) }
      @pass_number, @pass_decision, @pass_note, @pass_choice = input.values_at(:number, :decision, :review_note, :choice)
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "pass-returns"))
      item = Appointments::PassReturnReview.decide!(current_admin, row.id, number: @pass_number, decision: @pass_decision,
        ticket: input[:ticket], changes: input.permit(:choice).to_h.stringify_keys, note: @pass_note)
      notice = item["status"] == "rejected" ? "已驳回退次申请" : "已退回原卡一次"
      redirect_to location, notice: notice, status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "原单已更新，请核对最新进度", status: :see_other
    end

    def benefit_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:benefit_review)
      keys = Appointments::BenefitReview::INPUTS
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - keys - %w[number decision ticket review_note]).empty? && input.values.all? { |v| v.is_a?(String) }
      @benefit_edits = input.permit(*keys).to_h.stringify_keys
      @benefit_number, @benefit_decision, @benefit_note = input.values_at(:number, :decision, :review_note)
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "benefit-reviews"))
      unless params[:recalculate] == "1"
        item = Appointments::BenefitReview.decide!(current_admin, row.id, number: @benefit_number, decision: @benefit_decision,
          ticket: input[:ticket], changes: @benefit_edits, note: @benefit_note)
        message = { "succeeded" => "已按核准方案办理", "pending" => "部分权益待补办，请查看原单记录", "rejected" => "已驳回权益申请" }
        return redirect_to location, notice: message.fetch(item["status"]), status: :see_other
      end
      show
      render :show, status: flash.now[:alert] ? :unprocessable_content : :ok
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "原单已更新，请核对最新进度", status: :see_other
    end

    def overtime_refund_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:extra_review)
      keys = Appointments::OvertimeRefundReview::INPUTS
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - keys - %w[ticket segment decision review_note number]).empty? && input.values.all? { |v| v.is_a?(String) }
      @extra_edits = input.permit(*keys).to_h.stringify_keys
      @extra_segment, @extra_number, @extra_decision, @extra_note = input.values_at(:segment, :number, :decision, :review_note)
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "extra-refund-#{@extra_number}"))
      unless params[:recalculate] == "1"
        if params.key?(:recalculate) || (@extra_decision == "approve" && params[:confirm_review] != "1")
          raise Catalog::Error, "请先核对本段最新试算，在确认方案中通过审核"
        end
        result = Appointments::OvertimeRefundReview.decide!(current_admin, row.id, segment: @extra_segment,
          number: @extra_number, decision: @extra_decision, ticket: input[:ticket], changes: @extra_edits, note: @extra_note)
        message = result["status"] == "approved" ? "本段退款已核准，待出款" : "已驳回，已释放本笔占用"
        return redirect_to location, notice: message, status: :see_other
      end
      show
      render :show, status: flash.now[:alert] ? :unprocessable_content : :ok
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "本段已更新，请核对最新进度", status: :see_other
    end

    def service_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:service_review)
      keys = Appointments::ServiceRefundReview::INPUTS
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - keys - %w[ticket decision review_note number]).empty? && input.values.all? { |v| v.is_a?(String) }
      @service_edits = input.permit(*keys).to_h.stringify_keys
      @review_number, @review_decision, @service_note = input.values_at(:number, :decision, :review_note)
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "service-refund-#{@review_number}"))
      unless params[:recalculate] == "1"
        result = Appointments::ServiceRefundReview.decide!(current_admin, row.id, number: @review_number, decision: @review_decision,
          ticket: input[:ticket], changes: @service_edits, note: @service_note)
        message = result["status"] == "approved" ? "退款已核准，待出款" : "已驳回，已释放本笔占用"
        return redirect_to location, notice: message, status: :see_other
      end
      show
      render :show, status: flash.now[:alert] ? :unprocessable_content : :ok
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      redirect_to location, alert: "审核信息已更新，请核对最新进度", status: :see_other
    end

    def refund_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "cancellation"))
      input = params.require(:refund)
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - %w[ticket return_points coupon_action review_note]).empty? && input.values.all? { |value| value.is_a?(String) }
      @refund_edits = input.permit(:return_points, :coupon_action).to_h.stringify_keys
      @refund_note = input[:review_note]
      unless params[:recalculate] == "1"
        Appointments::RefundReview.approve!(current_admin, row.id, ticket: input[:ticket], changes: @refund_edits, note: @refund_note)
        return redirect_to location, notice: "退款已核准，待原渠道办理", status: :see_other
      end
      show
      render :show
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout
      redirect_to location, alert: "本单办理进度已变化，请核实最新申请", status: :see_other
    end

    def refund_follow_up
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      if params[:operation].in?(%w[extra_reapply extra_restore])
        number = params[:refund_no]
        return head :bad_request unless number.is_a?(String) && Payments::NUMBER.match?(number)
        location = admins_order_path(row, @base.merge(list_page_params, anchor: "extra-refund-#{number}"))
        result = Appointments::OvertimeRefund.follow_up!(current_admin, row.id, segment: params[:segment],
          version: arrival_version, refund_no: number, action: params[:operation])
        if params[:operation] == "extra_reapply"
          redirect_to location, notice: "已关联前次加时退款，新申请待审核", status: :see_other
        elsif result
          redirect_to location, notice: "已按原方案处理本段差异", status: :see_other
        else
          redirect_to location, alert: "本段仍有差异，请核实原因", status: :see_other
        end
        return
      end
      service = params[:operation].in?(%w[service_reapply service_benefits])
      anchor = service ? "service-refunds" : "cancellation"
      if service && params[:refund_no].is_a?(String) && Payments::NUMBER.match?(params[:refund_no])
        anchor = "service-refund-#{params[:refund_no]}"
      end
      location = admins_order_path(row, @base.merge(list_page_params, anchor: anchor))
      handler = service ? Appointments::ServiceRefundExecution : Appointments::RefundExecution
      result = handler.follow_up!(current_admin, row.id, version: arrival_version,
        refund_no: params[:refund_no], action: params[:operation])
      if params[:operation].in?(%w[reapply service_reapply])
        redirect_to location, notice: "已关联前次退款，新申请待审核", status: :see_other
      elsif result
        redirect_to location, notice: "未完成的权益已处理", status: :see_other
      else
        redirect_to location, alert: "仍有权益差异，请核实原因", status: :see_other
      end
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error, ActiveRecord::StaleObjectError, Payments::InvalidResult => error
      redirect_to location, alert: error.is_a?(Catalog::Error) ? error.message : "办理依据已变化，请核实原单", status: :see_other
    end

    def cancellation_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      location = admins_order_path(row, @base.merge(list_page_params, anchor: "cancellation"))
      Appointments::Cancellation.review!(current_admin, row.id, version: arrival_version, party: params[:party], note: params[:review_note])
      redirect_to location, notice: "已登记取消责任，现金退款另行办理", status: :see_other
    rescue Patients::Denied, Marketing::Denied
      head :forbidden
    rescue Catalog::Error, Marketing::Error, Points::Error => error
      redirect_to location, alert: error.is_a?(Catalog::Error) ? error.message : "请核实原权益记录", status: :see_other
    end

    def termination
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      input = params.require(:termination).permit(:decision, :review_note, :segment, :commission, :refund, :pass, :responsibility, checks: [])
      Appointments::Completion.handle!(current_admin, row.id, version: arrival_version, decision: input[:decision],
        checks: input[:checks], note: input[:review_note], segment: Directory.id(input[:segment]),
        commission: input[:commission], refund: input[:refund], pass: input[:pass], responsibility: input[:responsibility])
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "completion")),
        notice: "已登记履约结果，涉及实际退费或结算的请另行核实", status: :see_other
    rescue Patients::Denied, Marketing::Denied
      head :forbidden
    rescue Catalog::Error, Marketing::Error => error
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "completion")), alert: error.message, status: :see_other
    end

    def overtime_review
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.appointments.find(Directory.id(params[:id]))
      Appointments::OvertimeReview.record!(current_admin, row.id, version: arrival_version, segment: Directory.id(params[:segment]),
        decision: params[:decision], checks: params[:checks], note: params[:review_note])
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "overtime")),
        notice: "已登记本段核实结果，退款另行办理", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "overtime")), alert: error.message, status: :see_other
    end

    def fulfillment
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.find(Directory.id(params[:id]))
      date, time = params.values_at(:arrival_date, :arrival_time)
      if TakerSchedule.date(date) && time.is_a?(String) && TakerSchedule::TIME.match?(time)
        arrived_at = Time.zone.iso8601("#{date}T#{time}:00")
      end
      result = Appointments::Fulfillment.handle!(current_admin, row.id, version: arrival_version, operation: params[:operation],
        note: params[:review_note], checks: params.fetch(:checks, []), arrived_at: arrived_at, contact_result: params[:contact_result])
      message = { started: "已开始服务", cancelled: "已核实未履约，原单已取消" }[result]
      if result.in?(%i[conflict pass_review])
        return redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "fulfillment")),
          alert: "暂未开始，请核实本单#{result == :conflict ? '时段冲突' : '次卡和结清依据'}", status: :see_other
      end
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "fulfillment")),
        notice: message || "已登记核实结果", status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error, Marketing::Error => error
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "fulfillment")),
        alert: error.is_a?(Catalog::Error) ? error.message : "次卡状态已变化，请先核实原单", status: :see_other
    end

    def arrival_evidence
      response.headers["Cache-Control"] = "private, no-store"
      return head :forbidden unless user_access.coordinate_orders? && params[:evidence].in?(%w[photo location])
      row = @scope.find(Directory.id(params[:id]))
      photo = params[:evidence] == "photo"
      result = Appointments::Fulfillment.evidence(current_admin, row.id, version: arrival_version, photo: photo)
      if photo
        send_data result.last, type: result.first, disposition: "inline", filename: "arrival.#{MediaUpload::IMAGES.key(result.first)}"
      else
        render plain: "签到时定位（纬度、经度） #{result.join('，')}"
      end
    rescue Patients::Denied, Catalog::Error, MediaUpload::Invalid, ActiveRecord::RecordNotFound
      head :not_found
    end

    def change_arrangement
      return head :forbidden unless user_access.coordinate_orders?
      row = @scope.find(Directory.id(params[:id]))
      version = params[:version].to_i if params[:version].is_a?(String) && params[:version].match?(/\A\d+\z/)
      if params[:operation] == "propose"
        Appointments::Change.propose!(current_admin, row.id, version: version, ticket: params[:ticket])
        message = "方案已保存，待下单人确认。原预约暂不变更。"
      else
        updated = Appointments::Change.resolve!(current_admin, row.id, version: version, operation: params[:operation],
          note: params[:review_note], origin: params[:responsibility])
        repeated = params[:operation] == "handover" && updated == version
        message = repeated ? "这条交接意见已登记，未重复记录" : "已登记处理结果"
      end
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "change")), notice: message, status: :see_other
    rescue Patients::Denied
      head :forbidden
    rescue Catalog::Error => error
      redirect_to admins_order_path(row, @base.merge(list_page_params, anchor: "change")), alert: error.message, status: :see_other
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
    rescue ActiveRecord::Deadlocked
      redirect_to admins_order_path(order, @base.merge(list_page_params, anchor: "dispatch")),
        alert: "本次操作未完成，请核对最新邀请状态后再办理", status: :see_other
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

    def arrival_version
      params[:version].to_i if params[:version].is_a?(String) && params[:version].match?(/\A\d+\z/)
    end

    def prepare_extra_review
      @extra_number ||= params[:extra_number]
      return unless @extra_number
      @extra_segment ||= params[:segment]
      @extra_decision ||= params[:extra_decision]
      raise ActiveRecord::RecordNotFound unless @ledger.rows.any? { |row| row.id == Directory.id(@extra_segment) }
      quote = Appointments::OvertimeRefundReview.preview(current_admin, @order.id, segment: @extra_segment,
        number: @extra_number, decision: @extra_decision, changes: @extra_edits || {})
      if @ledger.rows.any? { |row| row.id == Directory.id(@extra_segment) && row.lock_version == quote.basis.dig("cash", "version") }
        @extra_quote = quote
      else
        flash.now[:alert] = "本段已更新，请刷新后核对最新进度"
      end
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      if @extra_edits.present?
        @extra_draft ||= @extra_edits
        # A commission error must not reset the reviewed price or responsibility.
        cash = @extra_edits.slice("amount", "party")
        @extra_edits = cash == @extra_edits ? {} : cash
        retry
      end
    end

    def prepare_pass_return
      return unless @order.pass_returns.any?
      if Marketing.access("plan", current_admin, user_access).include?(:records) && user_access.users.exists?(@order.user_id)
        @pass_card = PassCard.find_by(id: @order.checkout["card_id"], holder_id: @order.user_id)
      end
      @pass_number ||= params[:pass_number]
      return unless @pass_number
      @pass_decision ||= params[:pass_decision]
      quote = Appointments::PassReturnReview.preview(current_admin, @order.id, number: @pass_number, decision: @pass_decision)
      if @order.lock_version == quote.basis["version"]
        @pass_quote = quote
      else
        flash.now[:alert] = "退次记录已变化，请刷新后核实"
      end
    rescue Patients::Denied
      flash.now[:alert] = "当前无权处理本笔退次，请核对授权和申请人"
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
    end

    def prepare_benefit_review
      @benefit_number ||= params[:benefit_number]
      return unless @benefit_number
      @benefit_decision ||= params[:benefit_decision]
      quote = Appointments::BenefitReview.preview(current_admin, @order.id, number: @benefit_number,
        decision: @benefit_decision, changes: @benefit_edits || {})
      if @order.lock_version == quote.basis["version"]
        @benefit_quote = quote
      else
        flash.now[:alert] = "权益记录已更新，请刷新核实"
      end
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      if @benefit_edits.present?
        @benefit_draft = @benefit_edits
        @benefit_edits = {}
        retry
      end
    end

    def prepare_service_review
      ids = (@order.pass_returns + @order.benefit_reviews + @order.service_refunds + @ledger.rows.flat_map(&:overtime_refunds)).filter_map { |item| item["reviewer_id"] }
      @reviewers = Admin.where(id: ids).pluck(:id, :name).to_h.compact_blank
      @review_number ||= params[:review_number]
      @review_decision ||= params[:review_decision]
      return unless @review_number
      @service_quote = Appointments::ServiceRefundReview.preview(current_admin, @order.id,
        number: @review_number, decision: @review_decision, changes: @service_edits || {})
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      if @service_edits.present?
        @service_draft = @service_edits
        @service_edits = {}
        retry
      end
    end

    def prepare_refund
      @refund_quote = Appointments::RefundReview.preview(current_admin, @order.id, changes: @refund_edits || {})
    rescue Catalog::Error => error
      if @refund_edits.present?
        flash.now[:alert] = error.message
        @refund_edits = {}
        retry
      end
      @refund_blocked = error.message
    end

    def prepare_change
      @plan = @order.details.fetch("change", {})
      @events = @order.details.fetch("arrangement_history", []).reverse
      @serving = Appointments::Change.handover?(@order)
      @exit_pending = Appointments::Change.pending_exit?(@order)
      @review = Appointments::Change.unavailable?(@order) || @candidates == []
      @editable_change = Appointments::Change.actionable?(@order)
      @open_change = @plan["state"].in?(Appointments::Change::OPEN)
      @change_visible = @events.any? || @serving || @review || @exit_pending || (@editable_change && @order.taker_id)
      return unless @editable_change && !@exit_pending && (@open_change || @review || @order.taker_id)
      return if @order.invited?(@order.assignment["attempt_no"]) && @order.invitation_due <= Time.current

      @time_change = @plan["requested_start_at"] && @open_change ? Time.zone.iso8601(@plan["requested_start_at"]) : @order.scheduled_at
      return unless params.key?(:change_date) || params.key?(:change_time)

      date, time = params.values_at(:change_date, :change_time)
      raise Catalog::Error, "请选择有效日期和开始时间" unless TakerSchedule.date(date) && time.is_a?(String) && TakerSchedule::TIME.match?(time)
      @time_change = Time.zone.iso8601("#{date}T#{time}:00")
      @options = Appointments::Change.options(current_admin, @order.id, version: @order.lock_version, at: @time_change)
    rescue Catalog::Error => error
      @change_error = error.message
    rescue Patients::Denied
      head :forbidden
    end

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
      @apps = OrderList.app_options(user_access)
      source = user_app_filter_id&.to_i
      raise ActiveRecord::RecordNotFound if source && !@apps.key?(source)

      @filters = { q: params.permit(:q)[:q]&.strip&.first(100).presence,
        status: params[:status].presence_in(OrderList::STATES.keys), material: params[:material].presence_in(OrderList::MATERIALS.keys),
        cancellation: params[:cancellation].presence_in(OrderList::CANCELLATIONS.keys),
        review: (params[:review].presence_in(OrderList::REVIEWS.keys) if user_access.coordinate_orders?),
        complaint: (params[:complaint].presence_in(OrderList::COMPLAINTS.keys) if user_access.coordinate_orders?),
        completion: params[:completion].presence_in(OrderList::COMPLETIONS.keys),
        extra: params[:extra].presence_in(OrderList::EXTRAS.keys),
        arrival: params[:arrival].presence_in(OrderList::ARRIVAL.keys),
        follow_up: params[:follow_up].presence_in(OrderList::FOLLOW_UP.keys),
        payment_status: params[:payment_status].presence_in(Order::PAYMENT_LABELS.keys),
        app_id: source, date_range: params.permit(:date_range)[:date_range].presence }.compact
      # Old links used status=materials or status=overdue. Keep the original
      # return path on detail forms and use the new group on the list.
      if (legacy = params[:status].presence_in(OrderList::GROUPS.keys)) && !@filters[:material]
        @filters[action_name == "index" ? :material : :status] = legacy
      end
      if params.key?(:complaint_log) || params.key?(:review_log)
        key, events = params.key?(:review_log) ? [ :review_log, Appointments::Reviews::ACTIONS ] : [ :complaint_log, Appointments::Complaint::ACTIONS ]
        raise ActiveRecord::RecordNotFound if @owner || !user_access.coordinate_orders?
        event = Log.operations_visible_to(current_admin, access: user_access).where(category: "appointment", target_type: "Order",
          action: events.keys).find(Directory.id(params[key]))
        @scope = @scope.where(id: event.target_id).or(@scope.for_parents(event.target_id))
        back = params.permit(back: %i[operation status page actor_id date_range from to])[:back]
        @origin = { key => event.id, back: back }.compact_blank
        @return = [ "返回日志详情", admins_operation_log_path(event, back || {}) ]
      end
      if params.key?(:desk)
        raise ActiveRecord::RecordNotFound if @origin.any? || !user_access.coordinate_orders? || action_name == "index"
        @origin = SharedTasks.filters(params)
        @scope = @scope.where(app_id: source) if source
        @desk_path = admins_tasks_path(@origin.merge(@filters.slice(:app_id, :q)).merge(list_page_params))
      end
      if params.key?(:focus) || params[:from] == "dashboard"
        raise ActiveRecord::RecordNotFound if @origin.any? || !user_access.coordinate_orders?
        if params.key?(:focus)
          focus = params[:focus].presence_in(DashboardOrders::FOCUS.keys)
          raise ActiveRecord::RecordNotFound unless focus
          @filters[:focus] = focus
        end
        @origin = { from: "dashboard" }
        @return = [ "返回工作台", admins_root_path ]
      end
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
