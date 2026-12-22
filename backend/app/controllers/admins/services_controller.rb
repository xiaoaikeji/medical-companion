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
    end

    def show
      @offers = @service.offers if @manage
      @levels = @service.level_rules if Memberships.allowed?(current_admin, user_access, :levels)
      @hospitals = Hospital.selectable.includes(:area).by_position
      @areas = Area.opened.by_position
      return unless params[:estimate]
      @estimate = params.expect(estimate: %i[at hospital_id area_id address overtime_units user_id app_id])
      @quote = ServiceBooking.check!(service: @service, at: Time.zone.iso8601(@estimate[:at].to_s),
        **@estimate.slice(:hospital_id, :area_id, :address).to_h.symbolize_keys,
        overtime_units: Integer(@estimate[:overtime_units].presence || 0))
    rescue ArgumentError, Catalog::Error => error
      flash.now[:alert] = error.is_a?(ArgumentError) ? "请核对预约时间和加时数量" : error.message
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
      @input = params.expect(service: [ *ServiceChange::FIELDS, { required_documents: [] } ])
      ServiceChange.new(@service, current_admin, @input).save!
      redirect_to admins_service_path(@service, @context), notice: "服务项目已保存", status: :see_other
    rescue Catalog::Denied
      raise
    rescue Catalog::Error, ActiveRecord::ActiveRecordError => e
      flash.now[:alert] = case e
      when Catalog::Error then e.message
      when ActiveRecord::RecordInvalid then e.record.errors.full_messages.join("，")
      else "保存失败，原设置未变化，请刷新重试"
      end
      @service.reload if @service.persisted?
      render :form, status: :unprocessable_content
    end

    private

    def load_scope
      rights = Catalog.access(current_admin, "service", user_access)
      @manage = rights.include?(:manage)
      raise Catalog::Denied unless rights.include?(:read) && (@manage || action_name.in?(%w[index show]))

      @tree = Catalog.tree("service", admin: current_admin)
      @filters = { q: user_list_query&.first(80), category_id: Directory.id(params[:category_id]),
        state: params[:state].presence_in(Service::STATES.keys) }.compact
      @context = @filters.merge(list_page_params)
      @service = Service.find(params[:id]) if params[:id]
    end
  end
end
