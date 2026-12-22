module Admins
  class MarketingOffersController < BaseController
    include MarketingAccess
    before_action :load_offers

    def index
      rows = @offers
      rows = rows.where("name ILIKE ?", "%#{MarketingOffer.sanitize_sql_like(@filters[:q])}%") if @filters[:q]
      rows = rows.where(enabled: @filters[:status] == "active") if @filters[:status]
      if @filters[:category_id]
        tree = Catalog.tree("plan", admin: current_admin)
        rows = rows.where(category_id: [ @filters[:category_id], *tree.descendants(@filters[:category_id]).map(&:id) ])
      end
      @pagy, @items = pagy(rows.order(id: :desc))
      ids = @items.map(&:id)
      counts = @coupon ? Coupon.where(replacement_for_id: nil) : PassPurchase.where.not(state: %w[closed refunded])
      @used = counts.where(marketing_offer_id: ids).group(:marketing_offer_id).count
    end

    def new
      @form = { "version" => "0", "days" => Marketing::Configuration.current(@kind)["days"], "period" => "days" }
      if @coupon && Marketing.coupons == PeizhenMarketing
        @form["channels"] = %w[admin claim]
        @form["points"] = Marketing::Configuration.current(@kind).fetch("points", true) ? "1" : "0"
      end
      render_form
    end

    def edit
      terms = @offer.terms
      @form = @offer.attributes.merge(terms).merge("version" => @offer.lock_version, "enabled" => @offer.enabled ? "1" : "0",
        "points" => terms["points"] ? "1" : "0", "gift" => terms["gift"] ? "1" : "0")
      %w[discount minimum price].each { |key| @form[key] = (terms[key].to_d / 100).to_s("F") if terms[key] }
      if @coupon
        @form["channels"] ||= %w[admin claim]
        @form["claim_start"] = Time.iso8601(terms["claim_from"]).in_time_zone.to_date if terms["claim_from"]
        @form["claim_finish"] = Time.iso8601(terms["claim_until"]).in_time_zone.to_date.yesterday if terms["claim_until"]
        @form["period"] = terms["start"] ? "fixed" : "days"
        @form["start"] = Time.iso8601(terms["start"]).in_time_zone.to_date if terms["start"]
        @form["finish"] = Time.iso8601(terms["end"]).in_time_zone.to_date.yesterday if terms["end"]
      else
        @form["groups"] = terms["groups"].each_with_index.to_h { |(title, group), i| [ i.to_s, group.merge("key" => title, "title" => group["title"] || title,
          "reference" => ((group["reference_cents"].to_d / 100).to_s("F") if group["reference_cents"])) ] }
      end
      render_form
    end

    def create
      persist
    end

    def update
      persist
    end

    def issue
      raise Marketing::Denied unless @coupon
      input = params.expect(issue: %i[user_no number reason version])
      account = user_access.users.find_by!(user_no: input[:user_no])
      coupon = Marketing::Coupons.issue!(offer: @offer, user: account, actor: current_admin, source: "admin",
        number: input[:number], reason: input[:reason], version: input[:version].to_s)
      redirect_to admins_offers_path(@kind, @context), notice: "已发放，领券记录 ##{coupon.id}", status: :see_other
    rescue Marketing::Error, Catalog::Error, ActiveRecord::ActiveRecordError => e
      redirect_to admins_offers_path(@kind, @context), alert: marketing_error(e), status: :see_other
    end

    private

    def load_offers
      @offers = MarketingOffer.where(kind: @kind)
      @offer = params[:id] ? @offers.find(params[:id]) : @offers.new
      @categories = []
      if !@coupon && Catalog.access(current_admin, "plan").intersect?(%i[read select])
        @categories = Catalog.tree("plan", admin: current_admin).options
      end
      @filters = { q: user_list_query&.first(80), status: params[:status].presence_in(%w[active disabled]),
        category_id: @categories.map(&:last).find { |id| id.to_s == params[:category_id] } }.compact
      @context = @filters.merge(list_page_params)
    end

    def render_form(status: :ok)
      @catalog = Catalog.options(admin: current_admin) if Catalog.source && (!Catalog.source.kind || Catalog.kinds.key?(Catalog.source.kind))
      @plans = if @coupon && Marketing.access("plan", current_admin, user_access).include?(:offers)
        MarketingOffer.where(kind: "plan", enabled: true).order(:id)
      else
        MarketingOffer.none
      end
      @form["groups"] = { "0" => {} } if !@coupon && @form["groups"].blank?
      render :form, status: status
    end

    def persist
      raw = params.require(:offer)
      raise ActionController::BadRequest unless raw.is_a?(ActionController::Parameters)
      @form = raw.permit(:name, :stock, :per_user, :version, :reason, :enabled, :discount, :minimum,
        :scope, :category_id, :period, :points, :start, :finish, :days, :price, :gift, :activation,
        :activate_days, :redeem, :reward_enabled, :unequal, :claim_start, :claim_finish, channels: [], items: [], plans: [], groups: [ :title, :units, :remove, :key, :minutes, :reference, { items: [] } ]).to_h
      @form["channels"] = Array(@form["channels"]).compact_blank if @coupon && Marketing.coupons == PeizhenMarketing
      if @form.key?("groups")
        groups = @form["groups"]
        unless groups.is_a?(Hash) && groups.all? { |k, v| k.match?(/\A\d+\z/) && v.is_a?(Hash) }
          raise ActionController::BadRequest
        end
      end
      if params[:add_group] && !@coupon
        groups = @form["groups"] ||= {}
        groups[(groups.keys.map(&:to_i).max.to_i + 1).to_s] = {}
        return render_form
      end
      Marketing::Configuration.save!(@offer, @form, actor: current_admin,
        confirmation: params[:subsidy_confirmation], preview: params[:forecast_preview] == "1")
      redirect_to admins_offers_path(@kind, @context), notice: "已保存", status: :see_other
    rescue PeizhenForecast::Review => error
      @forecast = error
      @offer.reload if @offer.persisted?
      render_form(status: error.token ? :unprocessable_content : :ok)
    rescue Marketing::Error, Catalog::Error, ActiveRecord::ActiveRecordError => e
      flash.now[:alert] = marketing_error(e)
      render_form(status: :unprocessable_content)
    end
  end
end
