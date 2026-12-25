module Admins
  class MembershipsController < BaseController
    before_action :load_account
    rescue_from Memberships::Error, ActiveRecord::ActiveRecordError, with: :failure
    rescue_from Memberships::Denied, with: -> { head :forbidden }

    def show
      @account = Memberships::Account.read(@user)
      @status = @account.status
      @origins = user_access.apps.where(provider: @user.platform).pluck(:appid, :nickname).to_h
      @pagy, @history = pagy(@account.events.order(id: :desc))
      @transactions = @account.records.order(id: :desc).includes(:parent, :refunds)
      if user_access.coordinate_orders?
        @pass_orders = user_access.orders.appointments.where(user_id: @user.id).where("details->'redemption' IS NOT NULL")
          .index_by { |order| "use.#{order.fulfillment['pass_entry_id']}" }
      end
      if Marketing.access("plan", current_admin, user_access).include?(:records)
        @card_sales = PassPurchase.where(user: @user, app_id: user_access.apps.select(:id))
          .where.not(payment_no: nil).index_by { |sale| "card.#{sale.id}" }
      end
      @purchases = @transactions.select { |row| row.kind == "purchase" }.group_by { |row| row.data.dig("previous", "purchase") }
      @pending = @account.records.where(kind: "refund").where("state = 'pending' OR data ->> 'follow_up' = 'true'").order(:id)
      @gift_key = SecureRandom.uuid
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
        purpose: "review/#{current_admin.id}/#{@user.id}/#{input[:number]}")
      raise Memberships::Conflict, "请刷新核对" unless expected

      if input[:amount].present?
        raise Memberships::Error, "请用元填写会费退款金额，最多两位小数" unless input[:amount].to_s.match?(/\A\d{1,8}(?:\.\d{1,2})?\z/)

        approved = (input[:amount].to_d * 100).to_i
      end
      Memberships::Account.write(@user, actor: current_admin, action: :review) do |account|
        account.review!(number: input[:number], expected: expected, choice: input[:choice], approved_cents: approved, reason: input[:reason], target: input[:target])
      end
      redirect_to admins_user_membership_path(@user, @context), notice: "已记录本单复核决定", status: :see_other
    end

    private

    def load_account
      return head :not_found unless Memberships.enabled?

      @user = user_access.users.find_by(id: params[:user_id])
      return head :not_found unless @user

      @rights = Memberships.access(current_admin, user_access)
      required = { "gift" => :gift, "review" => :review }.fetch(action_name, :read)
      return head :forbidden unless Memberships.allowed?(current_admin, user_access, required, @user)

      raise ActionController::BadRequest if params[:gift] && !params[:gift].is_a?(ActionController::Parameters)

      @back = user_list_context(params[:back])
      if @rights.include?(:roster) && params[:back].is_a?(ActionController::Parameters) && params[:back][:from] == "roster"
        @back = @back.slice("q", "page").merge(params[:back].permit(:from, :level).to_h)
      end
      @context = list_page_params.merge(back: @back)
    end

    def failure(error)
      raise error if action_name == "show" || error.is_a?(ActiveRecord::RecordNotFound)

      flash.now[:alert] = error.is_a?(Memberships::Error) ? error.message : "未保存，请重新核对"
      show
      render :show, status: :unprocessable_content
    end
  end
end
