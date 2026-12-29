module TakerScheduling
  extend ActiveSupport::Concern
  Selection = Data.define(:label, :tree, :items)
  OvertimeSlot = Data.define(:id, :parent_id, :from, :to, :pending)

  def schedule
    @day = params.fetch(:day, Date.current.cwday.to_s)
    load_schedule
  rescue TakerSchedule::Invalid => e
    redirect_to admins_taker_path(@taker, @context), alert: e.message
  end

  def update_schedule
    input = params.expect(shift: [ :day, :token, :changes, :focus, :mode, :confirmation, slots: [ [ :start, :end, :scope, service_ids: [] ] ] ])
    @day, @token = input.values_at(:day, :token)
    @changes = if input.key?(:changes)
      parse_changes(input[:changes])
    else
      { @day => { "mode" => input[:mode], "slots" => input[:slots].to_h.values } }
    end
    @focus = input[:focus] if @changes.key?(input[:focus])
    changed = TakerScheduleChange.new(current_admin, @taker).apply_batch!(
      key: @day, token: @token, changes: @changes, confirmation: input[:confirmation])
    month = TakerSchedule.date(@focus) || TakerSchedule.date(@day) || TakerSchedule.date(params[:month]) || Date.current
    redirect_to schedule_admins_taker_path(@taker, @context.merge(month: month.beginning_of_month.iso8601)),
      notice: changed ? "排班已更新，不改变已有预约。" : "排班没有变化。", status: :see_other
  rescue TakerScheduleChange::Review => review
    @review = review
    load_schedule
    render :schedule, status: :unprocessable_content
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

  def parse_changes(raw)
    edits = JSON.parse(raw.to_s)
    raise ActionController::BadRequest unless edits.is_a?(Hash) && edits.any?

    edits.each do |key, edit|
      raise ActionController::BadRequest unless TakerSchedule.period(key) == TakerSchedule.period(@day) && edit.is_a?(Hash)
      next if edit["mode"].in?(%w[rest restore]) && !edit.key?("slots")

      rows = edit["slots"]
      unless edit["mode"].in?(%w[work rest restore]) && rows.is_a?(Array) && rows.all? { |row| valid_slot?(row) }
        raise ActionController::BadRequest
      end
    end
    edits
  rescue TakerSchedule::Invalid, JSON::ParserError
    raise ActionController::BadRequest
  end

  def valid_slot?(slot)
    slot.is_a?(Hash) && slot.values_at("start", "end", "scope").all? { |v| v.is_a?(String) } &&
      slot.fetch("service_ids", []).is_a?(Array)
  end

  def load_overtime_slots
    scope = user_access.orders
    parents = scope.appointments.where(taker_id: @taker.id)
    rows = scope.for_parents(parents.where(status: "in_service").ids)
      .or(scope.for_parents(parents.where(status: "pending_completion").ids).where(status: "pending_payment"))
      .where(status: %w[pending_payment scheduled in_service pending_completion])
      .where("details->>'extension_state' IS DISTINCT FROM 'review'")
      .where("scheduled_at < ? AND scheduled_at + (details->>'extra_minutes')::bigint * interval '1 minute' > ?",
        @month.next_month.in_time_zone, @month.in_time_zone).order(:scheduled_at, :id)
      .select(:id, :scheduled_at, :status, :details)
    @overtime_slots = rows.map do |row|
      from = row.scheduled_at
      to = from + row.details.fetch("extra_minutes").minutes
      pending = row.status == "pending_payment"
      # Count a segment once in the dialog, but mark every occupied day in [from, to).
      date = [ from.to_date, @month ].max
      while date <= @month.end_of_month && date.in_time_zone < to
        counts = @days.fetch(date.iso8601)[:overtime] ||= Hash.new(0)
        counts[pending ? :held : :paid] += 1
        date += 1
      end
      OvertimeSlot.new(row.id, row.parent_order_id, from, to, pending)
    end
  end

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
    load_overtime_slots if user_access.read_orders?
    return unless params[:day] || @error || @review

    @editor = { anchor: @day, focus: @focus || @day, changes: @changes || {}, weekly: @data.fetch("weekly", {}) }
    @editor[:dates] = @data.fetch("dates", {}) if @date
    @token ||= TakerScheduleChange.new(current_admin, @taker).token(@day)
    services = Service.supplying.order(:sort, :id)
    items = services.to_h do |service|
      [ service.id, Catalog::Item.new(service.id, "#{service.name} · #{service.code}", service.category_id, true) ]
    end
    @options = Selection.new("服务项目", Catalog.tree("service"), items)
  end
end
