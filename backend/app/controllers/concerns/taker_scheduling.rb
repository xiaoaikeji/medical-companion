module TakerScheduling
  extend ActiveSupport::Concern
  Selection = Data.define(:label, :tree, :items)

  def schedule
    @day = params.fetch(:day, Date.current.cwday.to_s)
    load_schedule
  rescue TakerSchedule::Invalid => e
    redirect_to admins_taker_path(@taker, @context), alert: e.message
  end

  def update_schedule
    input = params.expect(shift: [ :day, :token, :mode, slots: [ [ :start, :end, :scope, service_ids: [] ] ] ])
    @day, @token, @mode = input.values_at(:day, :token, :mode)
    @rows = input[:slots].to_h.values
    changed = TakerScheduleChange.new(current_admin, @taker).apply!(key: @day, token: @token, mode: @mode, rows: @rows)
    month = TakerSchedule.date(@day) || TakerSchedule.date(params[:month]) || Date.current
    redirect_to schedule_admins_taker_path(@taker, @context.merge(month: month.beginning_of_month.iso8601)),
      notice: changed ? "排班已更新，不改变已有预约。" : "排班没有变化。", status: :see_other
  rescue TakerSchedule::Invalid => e
    raise ActionController::BadRequest unless TakerSchedule.date(@day) || @day.to_s.match?(/\A[1-7]\z/)

    @error = e.message
    load_schedule
    render :schedule, status: :unprocessable_content
  rescue TakerChange::Conflict, ActiveRecord::ActiveRecordError => e
    message = e.is_a?(TakerChange::Conflict) ? e.message : "排班未保存，请核对后重试。"
    redirect_to admins_taker_path(@taker, @context), alert: message, status: :see_other
  end

  private

  def load_schedule
    TakerSchedule.period(@day)
    @date = TakerSchedule.date(@day)
    @month = (@date || TakerSchedule.date(params[:month]) || Date.current).beginning_of_month
    @data = @taker.schedule
    calendar = TakerSchedule.new(@data)
    @days = (@month..@month.end_of_month).to_h do |day|
      periods = calendar.on(day)&.map { |slot| [ slot["start"], slot["end"], slot.key?("service_ids") ] }
      [ day.iso8601, { adjusted: @data.fetch("dates", {}).key?(day.iso8601), periods: periods } ]
    end
    return unless params[:day] || @error

    @exception = @date && @data.fetch("dates", {}).key?(@day)
    slots = @date ? TakerSchedule.new(@data).on(@date) : @data.dig("weekly", @day)
    @rows ||= Array(slots)
    @mode ||= slots == [] ? "rest" : "work"
    @token ||= TakerScheduleChange.new(current_admin, @taker).token(@day)
    services = Service.supplying.order(:sort, :id)
    items = services.to_h do |service|
      [ service.id, Catalog::Item.new(service.id, "#{service.name} · #{service.code}", service.category_id, true) ]
    end
    @options = Selection.new("服务项目", Catalog.tree("service"), items)
  end
end
