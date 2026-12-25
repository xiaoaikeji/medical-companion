module Admins
  class BenefitsController < BaseController
    include MarketingAccess
    before_action :scope_records

    def index
      rows = @records
      if (query = @filters[:q])
        people = user_access.users.matching_identity(query, verified_mobile: user_access.mobile?).select(:id)
        matches = rows.where(user_id: people)
        if @coupon
          rows = matches.or(visible_orders(rows).where(order_number: query))
        else
          rows = matches.or(rows.where(id: PassCard.where(holder_id: people).select(:pass_purchase_id))).or(visible_orders(rows).where(number: query))
        end
      end
      rows = rows.where(marketing_offer_id: @filters[:offer_id]) if @filters[:offer_id]
      rows = rows.where(app_id: @filters[:app_id]) if @filters[:app_id]
      if (state = @filters[:state])
        rows = @coupon ? rows.with_status(state) : rows.where(state: state == "refunded" ? %w[refunded retired] : state)
      end
      @pagy, @items = pagy(rows.order(id: :desc))
      load_people(@items)
    end

    def show
      load_people([ @record ])
      @detail_context = @context.merge(params.permit(:entry_page, :event_page).to_h.select { |_, v| v.to_s.match?(/\A[1-9]\d{0,8}\z/) })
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
      @actors = Admin.where(id: actor_ids).select(:id, :name, :username).index_by(&:id)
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
        @states = %w[available future held used expired replaced]
      else
        ids = PassCard.where(holder_id: users).select(:pass_purchase_id)
        @records = PassPurchase.where(user_id: users).or(PassPurchase.where(id: ids)).preload(pass_card: :pass_entries)
        @records = @records.where(id: PassCard.where(holder: @owner).select(:pass_purchase_id)) if @owner
        @states = %w[reserved paid closed refunded]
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
      @context = @filters.merge(list_page_params)
      @record = @records.find(params[:id]) if params[:id]
    end

    def load_people(rows)
      ids = rows.map(&:user_id)
      ids += rows.filter_map { |row| row.pass_card&.holder_id } unless @coupon
      @people = user_access.users.where(id: ids).index_by(&:id)
    end
  end
end
