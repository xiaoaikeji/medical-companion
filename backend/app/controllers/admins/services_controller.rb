module Admins
  class ServicesController < BaseController
    before_action :load_scope
    rescue_from Catalog::Denied, with: -> { render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden }

    def index
      rows = Service.order(:sort, :id)
      if @filters[:q]
        pattern = "%#{Service.sanitize_sql_like(@filters[:q])}%"
        rows = rows.where("name ILIKE ? OR code ILIKE ?", pattern, pattern)
      end
      if (id = @filters[:category_id])
        rows = rows.where(category_id: [ id ] + @tree.descendants(id).map(&:id))
      end
      rows = case @filters[:state]
      when "selling" then rows.for_sale
      when "closed" then rows.supplying.where("rules->>'sale_closed' = 'true'")
      when "paused" then rows.where(enabled: false, deleted_at: nil)
      when "archived" then rows.where.not(deleted_at: nil)
      else rows
      end
      @pagy, @items = pagy(rows)
      render layout: false if request.xhr?
    end

    def show
      load_benefits
      if @service.location_type == "hospital"
        @hospitals = Hospital.selectable.includes(:area).by_position
      else
        @areas = Area.opened.by_position
      end
      @sources = estimate_sources if @manage && Marketing.checkout
      return unless params[:estimate]

      @estimate = params.expect(estimate: %i[at date time hospital_id area_id address overtime_units user_no app_id])
      if @estimate[:user_no].present?
        raise Catalog::Denied unless @sources
        @buyer = estimate_accounts.find_by(user_no: @estimate[:user_no].strip)
        @buyer_option = buyer_options([ @buyer ]).first if @buyer
      end
      slot = @estimate.slice(:hospital_id, :area_id, :address).to_h.symbolize_keys.merge(
        at: estimate_time, overtime_units: Integer(@estimate[:overtime_units].presence || 0))
      @redemption_only = @service.state == "closed"
      @quote = ServiceBooking.check!(service: @service, redemption: @redemption_only, **slot)
      return if @estimate[:user_no].blank?

      app = @sources.find_by(id: Directory.id(@estimate[:app_id]))
      raise Marketing::Denied unless @buyer && app
      PeizhenCheckout.verify!(@buyer, app)
      if Marketing.access("plan", current_admin, user_access).include?(:records)
        @cards = PeizhenCheckout.cards(user: @buyer, service: @service, at: slot[:at])
      end
      @paths = PeizhenCheckout.choices(user: @buyer, app: app, service: @service.code, slot: slot) unless @redemption_only
      @balance = Points::Book.read(@buyer).available if Points.enabled?
    rescue Catalog::Denied
      raise
    rescue Marketing::Denied
      @estimate_error = "请重新选择用户和该用户登录过的来源应用"
    rescue ArgumentError, Catalog::Error, Marketing::Error, Points::Error, Memberships::Error => error
      @estimate_error = error.is_a?(ArgumentError) ? "请核对预约日期、时间和加时数量" : error.message
    end

    def image
      return head :not_found unless @service.image.attached?

      send_data @service.image.download, type: @service.image.content_type, disposition: "inline"
    rescue ActiveStorage::FileNotFoundError
      head :not_found
    end

    def estimate_users
      raise Catalog::Denied unless @manage && Marketing.checkout

      rows = estimate_accounts
      if (query = @filters[:q])
        rows = rows.matching_identity(query, verified_mobile: user_access.mobile?)
      end
      render json: buyer_options(rows.order(id: :desc).limit(40).to_a)
    end

    def new
      @service = Service.new(rules: { "requires_presence" => true })
      render :form
    end

    def edit
      render :form
    end

    def create
      @service = Service.new
      update
    end

    def update
      @input = params.expect(service: [ *ServiceChange::FIELDS, { required_documents: [], requirements: {} } ])
      ServiceChange.new(@service, current_admin, @input).save!(confirmation: params[:subsidy_confirmation], preview: params[:forecast_preview] == "1")
      redirect_to admins_service_path(@service, @context), notice: "服务项目已保存", status: :see_other
    rescue PeizhenForecast::Review => error
      @forecast = error
      reset_form
      render :form, status: error.token ? :unprocessable_content : :ok
    rescue Catalog::Denied
      raise
    rescue MediaUpload::Invalid, MediaUpload::Failed => e
      reset_form
      @service.errors.add(:image, e.message)
      render :form, status: :unprocessable_content
    rescue Catalog::Error, ActiveRecord::ActiveRecordError => e
      field_errors = @service.errors.dup if e.is_a?(ActiveRecord::RecordInvalid) && e.record.equal?(@service)
      flash.now[:alert] = case e
      when Catalog::Error then e.message
      when ActiveRecord::RecordInvalid then e.record.errors.full_messages.join("，")
      else "保存失败，原设置未变化，请刷新重试"
      end
      reset_form
      @service.errors.copy!(field_errors) if field_errors
      render :form, status: :unprocessable_content
    end

    private

    def reset_form
      @service = @service.persisted? ? @service.reload : Service.new
      # A stale form must not carry an old removal into the newly loaded version.
      params[:service].delete(:remove_image)
      @reselect_cover = @input[:image].present? || @input[:remove_image] == "1"
    end

    def load_benefits
      if Memberships.allowed?(current_admin, user_access, :levels)
        @levels = @service.level_rules
        @edit_levels = Memberships.allowed?(current_admin, user_access, :manage_levels)
      end
      return unless @manage

      @offer_access = Marketing::KINDS.keys.index_with { |kind| Marketing.access(kind, current_admin, user_access) }
      @offer_access.select! { |_, rights| rights.include?(:offers) }
      @offers = @service.offers.group_by(&:kind) if @offer_access.any?
    end

    def estimate_time
      if @estimate.key?(:date) || @estimate.key?(:time)
        value = "#{@estimate[:date]}T#{@estimate[:time]}"
        raise ArgumentError unless value.match?(/\A\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d\z/)
        at = Time.zone.iso8601(value)
        raise ArgumentError unless at.strftime("%Y-%m-%dT%H:%M") == value
        return at
      end

      # Previously saved estimate links used a single datetime-local value.
      at = Time.zone.iso8601(@estimate[:at].to_s)
      @estimate[:date] = at.to_date.iso8601
      @estimate[:time] = at.strftime("%H:%M")
      at
    end

    def estimate_sources
      user_access.apps.wechat_mini_programs.where(status: "active").order(:id)
    end

    def estimate_identities
      user_access.identities.where(status: "active", apps: { id: estimate_sources.select(:id) })
    end

    def estimate_accounts
      user_access.users.where(platform: "wechat", status: "active", id: estimate_identities.select(:user_id))
    end

    def buyer_options(users)
      sources = estimate_identities.where(user_id: users.map(&:id)).pluck("user_apps.user_id", "apps.id").group_by(&:first)
      users.filter_map do |user|
        next unless (pairs = sources[user.id])
        { value: user.user_no, text: "#{user.display_name} · #{user.user_no}", apps: pairs.map(&:last) }
      end
    end

    def load_scope
      rights = Catalog.access(current_admin, "service", user_access)
      @manage = rights.include?(:manage)
      raise Catalog::Denied unless rights.include?(:read) && (@manage || action_name.in?(%w[index show image]))

      @tree = Catalog.tree("service", admin: current_admin)
      @filters = { q: user_list_query&.first(80), category_id: Directory.id(params[:category_id]),
        state: params[:state].presence_in(Service::STATES.keys) }.compact
      @context = @filters.merge(list_page_params)
      @service = Service.find(params[:id]) if params[:id]
    end
  end
end
