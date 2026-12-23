module Admins
  class AvailabilitiesController < BaseController
    before_action :load_origin

    def show
      prepare_fields
      query if params[:lookup]
    rescue Catalog::Error => e
      @issue = e.message
    end

    def buyers
      rows = buyer_scope
      term = user_list_query&.first(80)
      rows = rows.matching_identity(term) if term
      render json: rows.order(id: :desc).limit(40).map { |user| { value: user.user_no, text: buyer_label(user) } }
    end

    private

    def buyer_scope
      user_access.users.where(status: "active").select(:id, :platform, :nickname, :user_no)
    end

    def buyer_label(user) = "#{user.display_name} · #{user.user_no}"

    def load_origin
      @manage = Taker.manage?(current_admin, user_access)
      return head :forbidden unless @manage || current_admin.role == "customer_service"

      @origin = {}
      raise ActionController::BadRequest if params[:back] && !params[:back].is_a?(ActionController::Parameters)
      if params[:from_user].present?
        user = user_access.users.find(Directory.id(params[:from_user]))
        @person = Taker.live.find_by!(user_id: user.id)
        @origin = { from_user: user.id, back: user_list_context(params[:back]) }
        @back = [ "返回用户详情", admins_user_path(user, @origin[:back]) ]
      elsif params[:person].present? && @manage
        @person = Taker.live.find(Directory.id(params[:person]))
        context = params[:back]&.permit(:q, :area_id, :date_range, :status, :binding, :basis, :page, :from_user, :from_area, :from_log,
          back: %i[page history_page status follow_status app_id q operation date_range from to actor_id location_id])
        @origin = { person: @person.id, back: context }
        @back = [ "返回人员详情", admins_taker_path(@person, context || {}) ]
      elsif params[:from_service].present? && directory_readable?
        source = Service.find(Directory.id(params[:from_service]))
        @origin = { from_service: source.id, back: params[:back]&.permit(:q, :category_id, :state, :page, :skill_id, :kind, :related) }
        @back = [ "返回服务详情", admins_service_path(source, @origin[:back] || {}) ]
        return if action_name == "buyers"

        scope = Taker.live
        scope = scope.where(user_id: user_access.users.select(:id)) unless @manage
        @people = scope.order(:id).pluck(:nickname, :id)
        @person = scope.find(Directory.id(params[:person_id])) if params[:person_id].present?
      else
        head :forbidden
      end
    end

    def prepare_fields
      @services = Service.where(deleted_at: nil).order(:sort, :id).to_a
      id = Directory.id(params.fetch(:service_id, params[:from_service]))
      @service = @services.find { |row| row.id == id }
      @day = params.fetch(:day, Date.tomorrow.iso8601).to_s
      @buyer_no = params[:buyer_no].to_s.strip
      @buyer = buyer_scope.find_by(user_no: @buyer_no) if @buyer_no.match?(/\A\d{8}\z/)
      @buyer_choices = @buyer ? [ [ buyer_label(@buyer), @buyer.user_no ] ] : []
      return unless @service

      @hospital = @service.location_type == "hospital"
      @campuses = Hospital.current.by_position.preload(area: :parent) if @hospital
      @area = Area.find_by(id: Directory.id(params[:place])) unless @hospital
      @skills = Skill.where(id: @service.requirements.flatten, enabled: true).order(:sort, :id)
      @selected = Array(params[:skills]).map { |value| Directory.id(value) }.uniq if params[:lookup]
      if @person && @service.rules["manual_approval_required"]
        @approval = @person.approved?(id) ? "已授权" : "未授权"
      end
    end

    def query
      raise Catalog::Error, "请选择人员和服务项目" unless @person && @service
      date = TakerSchedule.date(@day)
      raise Catalog::Error, "请填写有效日期" unless date

      raise Catalog::Error, "所选下单用户不可用，请重新选择" if @buyer_no.present? && !@buyer
      now = Time.current
      earliest = now + @service.rules.fetch("advance_booking", 0).minutes
      @earliest = Time.zone.at((earliest.to_r / 60).ceil * 60)
      @result = TakerAvailability.for_day(taker: @person, service: @service, date: date, now: now,
        buyer_id: @buyer&.id, area_id: @area&.id, hospital_id: (@hospital ? params[:campus] : nil),
        selected_skill_ids: @selected)
    end
  end
end
