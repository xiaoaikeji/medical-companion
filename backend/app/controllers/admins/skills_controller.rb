module Admins
  class SkillsController < BaseController
    before_action :load_scope
    rescue_from Catalog::Denied, with: -> { render file: Rails.public_path.join("403.html"), layout: false, status: :forbidden }

    def index
      rows = Skill.order(:sort, :id)
      rows = rows.where("name ILIKE ?", "%#{Skill.sanitize_sql_like(@filters[:q])}%") if @filters[:q]
      rows = rows.where(kind: @filters[:kind]) if @filters[:kind]
      rows = rows.where(enabled: @filters[:state] == "active") if @filters[:state]
      @pagy, @items = directory_page(rows, @context[:page])
      @context[:page] = @pagy.page if @context[:page]
      @registered = @manage ? TakerSkill.where(skill_id: @items.map(&:id), taker_id: Taker.live.select(:id)).distinct.pluck(:skill_id) : []
      @counts = ServiceSkill.where(skill_id: @items.map(&:id)).group(:skill_id).distinct.count(:service_id)
    end

    def show
      rows = Service.where(id: @skill.service_skills.select(:service_id)).order(:id)
      @pagy, @services = directory_page(rows, @context[:related])
      @context[:related] = @pagy.page if @context[:related]
    end

    def new
      @skill = Skill.new(kind: @filters[:kind] || 1)
      render :form
    end

    def edit
      render :form
    end

    def create
      @skill = Skill.new
      update
    end

    def status
      input = params.expect(skill: %i[revision enabled linked_count registered])
      @skill.change_status!(current_admin, input)
      redirect_to admins_skills_path(@context), status: :see_other, notice: "已#{@skill.enabled? ? '启用' : '停用'}「#{@skill.name}」"
    rescue Catalog::Denied
      raise
    rescue Catalog::Error, ActiveRecord::ActiveRecordError => e
      message = e.is_a?(Catalog::Error) ? e.message : "状态未保存，请刷新后重试"
      redirect_to admins_skills_path(@context), status: :see_other, alert: message
    end

    def update
      @input = params.expect(skill: [ :kind, :name, :sort, :enabled, :note, :revision, *Skill::CHECKS.keys.map(&:to_sym) ])
      @skill.change!(current_admin, @input)
      redirect_to admins_skill_path(@skill, @context), status: :see_other, notice: "已保存技能资质"
    rescue Catalog::Denied
      raise
    rescue Catalog::Error, ActiveRecord::ActiveRecordError => e
      flash.now[:alert] = case e
      when Catalog::Error then e.message
      when ActiveRecord::RecordInvalid then e.record.errors.full_messages.join("，")
      else "保存失败，请核对名称并刷新重试"
      end
      @skill.reload if @skill.persisted?
      render :form, status: :unprocessable_content
    end

    private

    def directory_page(rows, page)
      pager, records = pagy(rows, page: page || 1)
      return [ pager, records ] if pager.page <= pager.last

      pagy(rows, page: pager.last, count: pager.count)
    end

    def load_scope
      rights = Catalog.access(current_admin, "service", user_access)
      @manage = rights.include?(:manage)
      raise Catalog::Denied unless rights.include?(:read) && (@manage || action_name.in?(%w[index show]))

      @filters = { q: user_list_query&.first(80), kind: Directory.id(params[:kind]).presence_in(Skill::KINDS.keys),
        state: params[:state].presence_in(%w[active disabled]) }.compact
      @context = @filters.merge(list_page_params)
      return unless params[:id]

      @skill = Skill.find(params[:id])
      @context[:related] = Directory.id(params[:related]) if params[:related].present?
      if (service_id = Directory.id(params[:service_id]))
        @context[:service_id] = service_id
        origin = params.permit(service_list: %i[q state category_id page])[:service_list]
        @context[:service_list] = origin if origin.present?
      end
    end
  end
end
