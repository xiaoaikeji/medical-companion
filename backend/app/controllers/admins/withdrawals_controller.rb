module Admins
  class WithdrawalsController < BaseController
    helper_method :operation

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
      # A successful transition can remove the row from a status filter.
      # Keep the listing filtered, and recheck all other constraints for the
      # one dialog requested by this administrator's redirect.
      eligible = rows
      rows = rows.where(status: @filters[:status]) if @filters[:status]
      listing = rows.preload(:user).order(id: :desc)
      @pagy, @records = pagy(:offset, listing, limit: 20)
      if @pagy.page > @pagy.last
        unless params.key?(:resume)
          flash.keep(:notice)
          flash.keep(:alert)
          return redirect_to admins_withdrawals_path(@base.merge(page: @pagy.last))
        end
        @pagy, @records = pagy(:offset, listing, limit: 20, page: @pagy.last)
      end
      return resume_dialog(eligible) if params.key?(:resume)

      return unless params.key?(:record)
      @record = rows.preload(:user, :funds).find(Directory.id(params[:record]))
      @masked_account = @record.masked_account if user_access.identifiers?
      if params.key?(:handle)
        @operation = operation(@record)
        return head :not_found unless @operation && params[:handle] == @record.status.to_s
        return
      end
      @movements = @record.funds.sort_by(&:id)
      if user_access.global? && (release = @movements.find { |fund| fund.kind == Fund::RELEASE })
        @movements.concat(recoveries(release))
      end
    rescue Catalog::Error => error
      redirect_to admins_withdrawals_path(@base), alert: error.message
    end

    def verify_account
      response.headers["Cache-Control"] = "private, no-store"
      result = handling.verify!(params.require(:ticket))
      render json: result
    rescue Patients::Denied, ActiveRecord::RecordNotFound, Catalog::Error
      head :not_found
    end

    def transfer_proof
      response.headers["Cache-Control"] = "private, no-store"
      type, content = handling.proof!(params[:attachment_id], params[:mode])
      disposition = params[:mode] == "download" ? "attachment" : "inline"
      send_data content, type: type, disposition: disposition, filename: "proof.#{MediaUpload::IMAGES.key(type)}"
    rescue Patients::Denied, MediaUpload::Invalid, ActiveRecord::RecordNotFound, Catalog::Error
      head :not_found
    end

    def handle
      input = params.expect(transfer_review: %i[ticket stamp decision checked amount recipient recipient_name transfer_no proof reason confirmed_failure])
      result = handling.call(input.to_h.symbolize_keys)
      message = if result == :replayed
        "这一步已办理，请核对原记录，勿重复转账"
      else
        { "approve" => "审核通过，款项仍冻结，等待人工打款", "reject" => "已驳回并全额解冻",
          "start" => "已标记打款中，仅本次经办人可核对收款信息和登记结果",
          "paid" => "已登记打款成功，勿重复转账", "failed" => "已登记确认失败并全额解冻" }.fetch(input[:decision])
      end
      context = return_context
      if result == :recorded && (status = { "approve" => 1, "start" => 5 }[input[:decision]])
        queue_dialog(context, status, advancing: true)
      end
      redirect_to admins_withdrawals_path(context), notice: message, status: :see_other
    rescue Patients::Denied, ActiveRecord::RecordNotFound
      head :not_found
    rescue Catalog::Error, MediaUpload::Invalid, MediaUpload::Failed => error
      context = return_context
      expected = Withdrawals::Handling::FROM[input[:decision]]
      queue_dialog(context, expected) if expected && params[:handle] == expected.to_s
      warning = input&.[](:decision) == "paid" ? "。若已转账，只补登记，切勿再次转账。" : ""
      redirect_to admins_withdrawals_path(context), alert: "#{error.message}#{warning}", status: :see_other
    end

    private

    def handling = Withdrawals::Handling.new(current_admin, params[:id])

    # The one-use redirect carries no account data, ticket or verification.
    # It cannot grant authority. The GET must resolve scope and operation anew.
    def queue_dialog(context, status, advancing: false)
      row = user_access.withdrawals.find_by(id: Directory.id(params[:id]), status: status)
      return unless row && operation(row)
      return if advancing && row.payable? && row.reviewer_id != current_admin.id

      context[:resume] = SecureRandom.hex(12)
      flash[:withdrawal_dialog] = [ context[:resume], current_admin.id, row.id, row.status, row.lock_version ]
    end

    def resume_dialog(eligible)
      nonce, actor, id, status, version = flash[:withdrawal_dialog]
      return unless nonce.present? && params[:resume] == nonce && actor == current_admin.id

      row = eligible.preload(:user).find_by(id: id, status: status, lock_version: version)
      return unless row && (@operation = operation(row))
      @record = row
    end

    def operation(row)
      return "审核提现" if row.pending? && user_access.review_withdrawals?
      return unless user_access.handle_transfers?
      return "办理打款" if row.payable?
      "登记结果" if row.processing? && row.handler_id == current_admin.id
    end

    def return_context
      params.permit(:page, :status, :channel, :app_id, :q, :date_range, :payee_id, :taker_id, :from_log,
        back: [ :page, :history_page, :status, :follow_status, :app_id, :q, :area_id, :basis, :binding, :date_range,
          :from_area, :from_user, :from_log, :operation, :actor_id, :from, :to,
          { back: %i[q status page app_id follow_status history_page location_id operation date_range actor_id] } ]).to_h.symbolize_keys
    end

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
