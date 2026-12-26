module Admins
  class MembershipsController < BaseController
    before_action :load_account
    rescue_from Memberships::Error, ActiveRecord::ActiveRecordError, with: :failure
    rescue_from Memberships::Denied, with: -> { head :forbidden }

    def show
      @account = Memberships::Account.read(@user)
      @status = @account.status
      @origins = user_access.apps.where(provider: @user.platform).pluck(:appid, :nickname).to_h
      if @desk_path
        prepare_task
        return render(:task) if action_name == "show"
        return
      end

      @pagy, @history = pagy(@account.events.order(id: :desc))
      @transactions = @account.records.order(id: :desc).includes(:parent, :refunds)
      if Memberships.policy == PeizhenMemberships
        visible = user_access.apps.ids
        @transactions = @transactions.reject do |row|
          purchase = row.parent || row
          purchase.fee_purchase? && !visible.include?(purchase.app_id)
        end
        @fees = @transactions.select(&:fee_purchase?)
        prepare_fee
      end
      if user_access.coordinate_orders?
        @pass_orders = user_access.orders.appointments.where(user_id: @user.id).where("details->'redemption' IS NOT NULL")
          .index_by { |order| "use.#{order.fulfillment['pass_entry_id']}" }
      end
      if Marketing.access("plan", current_admin, user_access).include?(:records)
        @card_sales = PassPurchase.where(user: @user, app_id: user_access.apps.select(:id))
          .where.not(payment_no: nil).index_by { |sale| "card.#{sale.id}" }
      end
      @purchases = @transactions.select { |row| row.kind == "purchase" }.group_by { |row| row.data.dig("previous", "purchase") }
      @pending = @account.records.where(kind: "refund").where.not(parent_id: @account.records.fees.select(:id)).where("state = 'pending' OR data ->> 'follow_up' = 'true'").order(:id)
      @gift_key = SecureRandom.uuid
    end

    def fee_review
      row = MembershipRecord.fees.find_by(id: params[:fee_id], user: @user)
      return head :forbidden unless row && user_access.apps.exists?(row.app_id)
      input = params.require(:service_review)
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - %w[number decision amount intent review_note ticket]).empty? && input.values.all? { |v| v.is_a?(String) }
      @review_number, @review_decision, @service_note = input.values_at(:number, :decision, :review_note)
      @service_edits = input.permit(:amount, :intent).to_h.stringify_keys
      unless params[:recalculate] == "1"
        result = MembershipFees::Review.decide!(current_admin, row.id, number: @review_number, decision: @review_decision,
          changes: @service_edits, ticket: input[:ticket], note: @service_note)
        notice = { "approved" => "已核准，待原路退款", "rejected" => "已驳回", "requested" => "已重新提交审核" }
        return redirect_to admins_user_membership_path(@user, @context.merge(fee_id: row.id, anchor: "fee-#{row.id}")),
          notice: notice.fetch(result["status"], "资格已处理"), status: :see_other
      end
      show
      render (@desk_path ? :task : :show), status: @fee_quote && !flash.now[:alert] ? :ok : :unprocessable_content
    rescue Catalog::Error, Memberships::Conflict => error
      flash.now[:alert] = error.message
      show
      render (@desk_path ? :task : :show), status: :unprocessable_content
    end

    def gift
      input = params.expect(gift: %i[level reason revision key])
      @gift_reason = input[:reason]
      @gift_level = input[:level]
      Memberships::Account.write(@user, actor: current_admin, action: :gift) do |account|
        account.gift!(code: input[:level], reason: input[:reason], expected: input[:revision], key: input[:key])
      end
      redirect_to admins_user_membership_path(@user, @context), notice: "赠送已记录", status: :see_other
    end

    def review
      input = params.expect(review: %i[number token choice reason target amount])
      expected = Rails.application.message_verifier(:member_review).verified(input[:token].to_s,
        purpose: "#{@desk_path ? 'desk' : 'review'}/#{current_admin.id}/#{@user.id}/#{input[:number]}")
      raise Memberships::Conflict, "请刷新核对" unless expected

      if input[:amount].present?
        raise Memberships::Error, "请用元填写会费退款金额，最多两位小数" unless input[:amount].to_s.match?(/\A\d{1,8}(?:\.\d{1,2})?\z/)

        approved = (input[:amount].to_d * 100).to_i
      end
      Memberships::Account.write(@user, actor: current_admin, action: :review) do |account|
        if @desk_path
          fresh = UserAccess.new(account.actor)
          raise Memberships::Denied unless AftercareTasks.levels(fresh, @context).exists?(user_id: @user.id, number: input[:number])
        end
        account.review!(number: input[:number], expected: expected, choice: input[:choice], approved_cents: approved, reason: input[:reason], target: input[:target])
      end
      redirect_to @desk_path || admins_user_membership_path(@user, @context), notice: "已记录本单复核决定", status: :see_other
    end

    private

    def prepare_task
      if params[:fee_id]
        @fees = MembershipRecord.fees.where(user: @user, app_id: user_access.apps.wechat_mini_programs.select(:id))
        @fees = @fees.where(app_id: @context[:app_id]) if @context[:app_id]
        @fees = [ @fees.find(params[:fee_id]) ]
        @purchases = @account.records.fees.where(app_id: user_access.apps.wechat_mini_programs.select(:id))
          .where("data#>>'{previous,purchase}' = ?", @fees.first.number).group_by { |r| r.data.dig("previous", "purchase") }
        prepare_fee
      else
        @pending = AftercareTasks.levels(user_access, @context).where(user: @user).preload(:parent).order(:id)
        raise ActiveRecord::RecordNotFound if @pending.empty?
      end
    end

    def prepare_fee
      @fee = @fees.find { |row| row.id.to_s == params[:fee_id] }
      @fee ||= @fees.find { |row| row.pending_refunds.present? || row.refund_items.any? { |r| r["follow_up"].present? } } if params[:fee_id].nil?
      @review_number ||= params[:review_number]
      @review_decision ||= params[:review_decision]
      return unless @fee && @review_number && @rights.include?(:review)
      @application = @fee.refund_items.find { |item| item["refund_no"] == @review_number }
      @fee_quote = MembershipFees::Review.preview(current_admin, @fee.id, number: @review_number, decision: @review_decision,
        changes: @service_edits || {})
    rescue Catalog::Error, Memberships::Conflict => error
      flash.now[:alert] = error.message
      if @service_edits.present?
        @service_draft, @service_edits = @service_edits, {}
        retry
      end
    end

    def load_account
      return head :not_found unless Memberships.enabled?

      @user = user_access.users.find_by(id: params[:user_id])
      return head :not_found unless @user

      @rights = Memberships.access(current_admin, user_access)
      required = { "gift" => :gift, "review" => :review, "fee_review" => :review }.fetch(action_name, :read)
      return head :forbidden unless Memberships.allowed?(current_admin, user_access, required, @user)

      raise ActionController::BadRequest if params[:gift] && !params[:gift].is_a?(ActionController::Parameters)

      @back = user_list_context(params[:back])
      if @rights.include?(:roster) && params[:back].is_a?(ActionController::Parameters) && params[:back][:from] == "roster"
        @back = @back.slice("q", "page").merge(params[:back].permit(:from, :level).to_h)
      end
      @context = list_page_params.merge(back: @back)
      return unless params[:desk].present?

      return head :forbidden unless user_access.review_memberships? && action_name.in?(%w[show review fee_review])
      @context = SharedTasks.context(params)
      @desk_path = admins_tasks_path(@context)
      if params[:fee_id]
        return head :forbidden if action_name == "review" || !params[:fee_id].to_s.match?(/\A[1-9]\d{0,17}\z/)
        scope = user_access.apps.wechat_mini_programs
        scope = scope.where(id: @context[:app_id]) if @context[:app_id]
        raise ActiveRecord::RecordNotFound unless MembershipRecord.fees.exists?(user: @user, id: params[:fee_id], app_id: scope.select(:id))
      elsif action_name == "fee_review"
        head :forbidden
      end
    end

    def failure(error)
      raise error if action_name == "show" || error.is_a?(ActiveRecord::RecordNotFound)

      flash.now[:alert] = error.is_a?(Memberships::Error) ? error.message : "未保存，请重新核对"
      show
      render (@desk_path ? :task : :show), status: :unprocessable_content
    end
  end
end
