module Admins
  class BenefitsController < BaseController
    include MarketingAccess
    before_action :scope_records

    def index
      rows = @records
      if @number_lookup
        rows = @number_lookup
      elsif (query = @filters[:q])
        people = user_access.users.matching_identity(query, verified_mobile: user_access.mobile?).select(:id)
        matches = rows.where(user_id: people)
        if @coupon
          rows = matches.or(visible_orders(rows).where(order_number: query))
        else
          rows = matches.or(rows.where(id: PassCard.where(holder_id: people).select(:pass_purchase_id))).or(visible_orders(rows).where(number: query))
        end
      end
      @pagy, @items = pagy(filtered_records(rows).order(id: :desc))
      load_people(@items)
      if @number_lookup && (sale = @items.first) && helpers.benefit_order_visible?(sale)
        @filters[:q] = @context[:q] = sale.number
      end
    end

    def show
      load_people([ @record ])
      @detail_context = @context.merge(entry_context)
      events = @record.marketing_events
      if @coupon
        @claim_number = events.where(action: "issue").pick(:number) if @record.source.in?(%w[claim newcomer]) && helpers.benefit_order_visible?(@record)
        @returned = events.exists?(action: "return", number: @record.order_number) && Marketing::Coupons.replaceable?(@record) if @record.status == "expired"
      elsif (@card = @record.pass_card)
        events = MarketingEvent.where(pass_purchase_id: @record.id).or(MarketingEvent.where(pass_card_id: @card.id))
        @entry_pagy, @entries = pagy(@card.pass_entries.order(id: :desc), page_key: "entry_page")
        if user_access.coordinate_orders?
          @pass_orders = user_access.orders.appointments.where(order_no: @entries.map(&:number), user_id: @card.holder_id)
            .where("checkout->>'card_id' = ? AND details->'redemption' IS NOT NULL", @card.id.to_s).index_by(&:order_no)
        end
      end
      @event_pagy, @events = pagy(events.order(id: :desc), page_key: "event_page")
      if @coupon && user_access.coordinate_orders?
        returns = @events.select { |event| event.action.in?(%w[replace return]) && Appointments::BenefitRequest::NUMBER.match?(event.facts["refund"].to_s) }
        @return_orders = user_access.orders.appointments.where(user_id: @record.user_id, order_no: returns.map(&:number),
          status: "completed", payment_status: "covered").index_by(&:order_no)
      end
      ids = @events.map(&:user_id) + Array(@entries).map(&:user_id)
      @people.merge!(user_access.users.where(id: ids).index_by(&:id))
      actor_ids = @events.filter_map { |event| event.actor_id if helpers.benefit_actor_visible?(event) }
      prepare_pass_review if @card && helpers.benefit_order_visible?(@record) && @people[@card.holder_id]
      @actors = Admin.where(id: actor_ids).select(:id, :name, :username).index_by(&:id)
    end

    def pass_review
      return head :forbidden if @coupon || !@rights.include?(:refund)
      input = params.require(:service_review)
      keys = PassSales::Review.inputs(@record)
      return head :bad_request unless input.is_a?(ActionController::Parameters) &&
        (input.keys - keys - %w[ticket decision review_note number]).empty? && input.values.all? { |v| v.is_a?(String) }
      @service_edits = input.permit(*keys).to_h.stringify_keys
      @review_number, @review_decision, @service_note = input.values_at(:number, :decision, :review_note)
      unless params[:recalculate] == "1"
        result = PassSales::Review.decide!(current_admin, @record.id, number: @review_number, decision: @review_decision,
          ticket: input[:ticket], changes: @service_edits, note: @service_note)
        @review_number = result.fetch("refund_no")
        notice = result["follow_up"].present? ? "仍有权益待核实" : pass_result(result)
        return redirect_to admins_benefit_path(@kind, @record, @context.merge(entry_context, anchor: "pass-refund-#{@review_number}")),
          notice: notice, status: :see_other
      end
      show
      render :show, status: flash.now[:alert] ? :unprocessable_content : :ok
    rescue Patients::Denied, Memberships::Denied
      head :forbidden
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      show
      render :show, status: :unprocessable_content
    end

    def adjust
      data = @adjustment = params.expect(adjustment: %i[number reason deadline holder])
      deadline = Date.iso8601(data[:deadline].to_s).in_time_zone.tomorrow
      args = { actor: current_admin, reason: data[:reason], number: data[:number] }
      if @coupon
        Marketing::Coupons.replace!(coupon: @record, user: @record.user, expires_at: deadline, **args)
      else
        card = @record.pass_card || raise(Marketing::Error, "请核对持卡状态")
        raise Marketing::Denied unless data[:holder].to_s == card.holder_id.to_s
        Marketing::Passes.extend!(card: card, user: card.holder, until_time: deadline, **args)
      end
      redirect_to admins_benefit_path(@kind, @record, @context), notice: "已处理", status: :see_other
    rescue Date::Error, Marketing::Error, ActiveRecord::ActiveRecordError => e
      flash.now[:alert] = e.is_a?(Date::Error) ? "请填写有效日期" : marketing_error(e)
      show
      render :show, status: :unprocessable_content
    end

    private

    def pass_result(item)
      { "approved" => "已核准，待原路退款", "requested" => "已关联原退款，新申请待审核", "rejected" => "已驳回，已解除本次限制" }.fetch(item["status"], "权益已处理")
    end

    def entry_context
      params.permit(:entry_page, :event_page).to_h.select { |_, v| v.to_s.match?(/\A[1-9]\d{0,8}\z/) }
    end

    def prepare_pass_review
      @sales = @record.refund_items.reverse
      @reviewers = Admin.where(id: @sales.pluck("reviewer_id")).index_by(&:id)
      @review_number ||= params[:review_number]
      @review_decision ||= params[:review_decision]
      return unless @review_number && @rights.include?(:refund)
      @sale = @sales.find { |item| item["refund_no"] == @review_number }
      @pass_quote = PassSales::Review.preview(current_admin, @record.id, number: @review_number, decision: @review_decision, changes: @service_edits || {})
    rescue Catalog::Error => error
      flash.now[:alert] = error.message
      if @service_edits.present?
        @service_draft, @service_edits = @service_edits, {}
        retry
      end
    rescue Patients::Denied, Memberships::Denied
      raise Marketing::Denied
    end

    def filtered_records(rows)
      rows = rows.where(marketing_offer_id: @filters[:offer_id]) if @filters[:offer_id]
      rows = rows.where(app_id: @filters[:app_id]) if @filters[:app_id]
      if (state = @filters[:state])
        rows = if @coupon
          rows.with_status(state)
        elsif state == "reviewing"
          visible_orders(rows).where("refund->'items' @> ?::jsonb", [ { status: "requested" } ].to_json)
        else
          rows.where(state: state == "refunded" ? %w[refunded retired] : state)
        end
      end
      rows
    end

    # A purchase number can look like a phone. Never send protected searches
    # (including a mask from an old link) to buyer or holder matching.
    def purchase_number_lookup
      return if @coupon || params[:desk].present? || user_access.mobile? || !params[:q].is_a?(String)

      number = params[:q].strip
      return unless number == "••••" || number.count("0-9") >= 11
      return @records.none unless BusinessNumber::FORMAT.match?(number)

      visible_orders(@records).where(number: number)
    end

    def visible_orders(rows)
      permitted = rows.where(user_id: user_access.users.select(:id))
      permitted.where(app_id: nil).or(permitted.where(app_id: @apps.keys))
    end

    def scope_records
      users = user_access.users.select(:id)
      @owner = user_access.users.find(params[:owner]) if params[:owner].present?
      if @coupon
        @records = Coupon.where(user_id: users)
        @records = @records.where(user_id: @owner.id) if @owner
        @states = %w[available future held used expired replaced closed]
      else
        ids = PassCard.where(holder_id: users).select(:pass_purchase_id)
        @records = PassPurchase.where(user_id: users).or(PassPurchase.where(id: ids)).preload(pass_card: :pass_entries)
        @records = @records.where(id: PassCard.where(holder: @owner).select(:pass_purchase_id)) if @owner
        @states = %w[reserved paid closed refunded reviewing]
      end
      @apps = user_access.apps.order(:id).index_by(&:id)
      raise ActiveRecord::RecordNotFound if params[:app_id].present? && !@apps.key?(user_app_filter_id.to_i)
      @app_counts = @apps.values.map(&:nickname).tally
      @back = user_list_context(params[:back]) if @owner
      if params[:origin].is_a?(ActionController::Parameters) && params[:origin][:from] == "offers" && @rights.include?(:offers)
        @origin = params[:origin].permit(:from, :status, :category_id, :q, :page).to_h
        @origin.delete("q") unless user_access.mobile? || !@origin["q"].to_s.match?(/(?:\d[ ()-]*){11}/)
      end
      @filters = { origin: @origin, q: user_list_query&.first(100), owner: @owner&.id, back: @back, state: params[:state].presence_in(@states),
        offer_id: params[:offer_id].to_s[/\A[1-9]\d{0,17}\z/], app_id: @apps.keys.find { |id| id.to_s == params[:app_id] } }.compact
      @number_lookup = purchase_number_lookup
      if @number_lookup
        # Only carry the displayed purchase's own number back to its filtered list.
        number = filtered_records(@number_lookup).where(id: params[:id]).pick(:number) if params[:id]
        @filters[:q] = number || "••••"
      end
      @context = @filters.merge(list_page_params)
      if params[:desk].present?
        return head :forbidden unless @kind == "plan" && action_name.in?(%w[show pass_review])
        @context = SharedTasks.context(params)
        @desk_path = admins_tasks_path(@context)
        @records = AftercareTasks.purchases(user_access)
        if action_name == "show" && @context[:desk].in?(%w[all collections]) && user_access.review_cards? && user_access.review_memberships?
          checks = ReceiptTasks.new(user_access, Time.current).purchase_checks
          @records = @records.or(AftercareTasks.purchases(user_access, unissued: true).where(id: checks))
        end
        @records = @records.where(app_id: @context[:app_id]) if @context[:app_id]
      end
      @record = @records.find(params[:id]) if params[:id]
    end

    def load_people(rows)
      ids = rows.map(&:user_id)
      ids += rows.filter_map { |row| row.pass_card&.holder_id } unless @coupon
      @people = user_access.users.where(id: ids).index_by(&:id)
    end
  end
end
