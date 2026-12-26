module Admins
  class WithdrawalsController < BaseController
    def index
      return head :forbidden unless user_access.read_withdrawals?

      rows = origin
      apps = user_access.apps.wechat_mini_programs.order(:id).pluck(:id, :nickname)
      counts = apps.map(&:last).tally
      @apps = apps.to_h do |id, title|
        name = title.presence || "微信小程序"
        [ id, title.blank? || counts[title] > 1 ? "#{name} · ##{id}" : name ]
      end
      @filters = params.permit(:q, :date_range).to_h.symbolize_keys.compact_blank
      @filters[:q] = @filters[:q].strip.first(100) if @filters[:q]
      if (source = user_app_filter_id)
        raise ActiveRecord::RecordNotFound unless @apps.key?(source.to_i)
        @filters[:app_id] = source.to_i
        rows = rows.where(app_id: @filters[:app_id])
      end
      if Withdrawal::STATES.keys.map(&:to_s).include?(params[:status])
        @filters[:status] = params[:status]
        rows = rows.where(status: @filters[:status])
      end
      if Withdrawals::Rules::CHANNELS.key?(params[:channel])
        @filters[:channel] = params[:channel]
        rows = rows.where("details#>>'{account,channel}' = ?", @filters[:channel])
      end
      @base = @origin.merge(@filters)
      days = list_filter_days(@filters[:date_range])
      return render :index, status: :unprocessable_content unless days
      rows = rows.where(created_at: days.begin.in_time_zone..) if days.begin
      rows = rows.where(created_at: ...days.end.tomorrow.in_time_zone) if days.end
      if @filters[:q]
        term = "%#{Withdrawal.sanitize_sql_like(@filters[:q])}%"
        accounts = user_access.users.where("user_no LIKE ?", term).select(:id)
        rows = rows.where("withdrawal_no LIKE ?", term).or(rows.where(user_id: accounts))
      end
      @pagy, @records = pagy(:offset, rows.preload(:user).order(id: :desc), limit: 20)
      return redirect_to admins_withdrawals_path(@base.merge(page: @pagy.last)) if @pagy.page > @pagy.last

      return unless params.key?(:record)
      @record = rows.preload(:user, :funds).find(Directory.id(params[:record]))
      @masked_account = @record.masked_account if user_access.identifiers?
      @movements = @record.funds.sort_by(&:id)
      if user_access.global? && (release = @movements.find { |fund| fund.kind == Fund::RELEASE })
        @movements.concat(recoveries(release))
      end
    rescue Catalog::Error => error
      redirect_to admins_withdrawals_path(@base), alert: error.message
    end

    private

    # A recovery still belongs to its original service order. Match the
    # exact release event, never proximity in time or a later wallet balance.
    def recoveries(release)
      Fund.where(user_id: release.user_id, kind: Fund::RECOVERY, order_id: user_access.commission_orders.select(:id))
        .where("idempotency_key = 'recovery:' || order_id::text || ?", ":release:#{release.id}")
        .preload(:order).order(:id)
    end

    def origin
      @origin = {}
      raise ActiveRecord::RecordNotFound if params.keys.intersection(%w[payee_id taker_id from_log]).many?
      if params.key?(:payee_id)
        @payee = user_access.users.find(Directory.id(params[:payee_id]))
        back = user_list_context(params[:back])
        @origin = { payee_id: @payee.id, back: back }
        @return = [ "返回用户详情", admins_user_path(@payee, back) ]
        return user_access.withdrawals.where(user_id: @payee.id)
      elsif params.key?(:taker_id)
        raise ActiveRecord::RecordNotFound unless Taker.manage?(current_admin, user_access)
        @person = Taker.live.find(Directory.id(params[:taker_id]))
        back = params.permit(back: [ :page, :q, :area_id, :status, :basis, :binding, :date_range, :from_area,
          :from_user, :from_log, { back: %i[q status page app_id follow_status history_page location_id operation date_range actor_id] } ])
        @origin = { taker_id: @person.id }.merge(back.to_h.symbolize_keys)
        @return = [ "返回人员详情", admins_taker_path(@person, @origin[:back] || {}) ]
        return user_access.taker_withdrawals(@person.id)
      elsif params.key?(:from_log)
        log = Log.operations_visible_to(current_admin, access: user_access).where(category: "withdrawal").find(Directory.id(params[:from_log]))
        back = params.permit(back: %i[operation page date_range actor_id status from to]).to_h
        @origin = { from_log: log.id }.merge(back.symbolize_keys)
        @return = [ "返回日志详情", admins_operation_log_path(log, back["back"] || {}) ]
        return user_access.withdrawals.where(id: log.target_id)
      end
      user_access.withdrawals
    end
  end
end
