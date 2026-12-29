module Admins
  # All counts, previews and links start with the current grant. Only the task
  # list counts individual cases. Each row here represents one appointment.
  class DashboardOrders
    STAGES = %w[pending_confirmation scheduled in_service pending_completion completed].freeze
    FOCUS = {
      "plan" => "待安排订单", "assign" => "今明两天待安排", "undated" => "时间未定",
      "today" => "今日服务", "priority" => "优先跟进订单", "visits" => "到场异常", "missed" => "超时投诉"
    }.merge(STAGES.to_h { |s| [ "today_#{s}", "今日服务 · #{Order::STATES.fetch(s)}" ] })
      .merge(STAGES.first(3).to_h { |s| [ "alert_#{s}", "今日需跟进 · #{Order::STATES.fetch(s)}" ] }).freeze
    Preview = Data.define(:count, :orders)
    ALERT = "CASE WHEN fulfillment_key = 'expired' THEN 'expired' ELSE visit_flags.issue END".freeze
    attr_reader :day

    def initialize(access, now, tasks = nil)
      raise Patients::Denied unless access.coordinate_orders?

      @orders = access.orders.appointments
      @now = now
      @day = now.to_date
      @tasks = tasks || SharedTasks.new(access, now)
    end

    def trend
      days = ((day - 6)..day).to_a
      counts = @orders.where(created_at: days.first.in_time_zone...day.tomorrow.in_time_zone)
        .group("DATE(created_at AT TIME ZONE 'Asia/Shanghai')").count
      days.index_with { |date| counts.fetch(date, 0) }
    end

    # rows is the OrderList projection, with the current invitation status.
    def filter(rows, key)
      case key
      when "plan" then assigned_window(rows).or(undated(rows))
      when "assign" then assigned_window(rows)
      when "undated" then undated(rows)
      when "priority", "visits", "missed"
        rows.where(id: urgent(key).select(:id))
      when "today" then today(rows)
      else
        kind, stage = key.split("_", 2)
        group = today(rows).where(status: stage)
        kind == "alert" ? with_alerts(group).where("(#{ALERT}) IS NOT NULL") : group
      end
    end

    def progress
      counts = with_alerts(today(projected)).group(:status, Arel.sql(ALERT)).count
      STAGES.index_with do |stage|
        groups = counts.select { |(status, _), _| status == stage }
        reasons = groups.keys.map(&:last).compact
        reason = reasons.first if reasons.one?
        [ groups.values.sum, groups.values.sum - groups.fetch([ stage, nil ], 0), reason ]
      end
    end

    def arrangements
      rows = projected
      {
        "assign" => preview(assigned_window(rows).select(:fulfillment_key).order(:scheduled_at, :id), 4),
        "undated" => preview(undated(rows).select(:fulfillment_key).order(:created_at, :id), 2)
      }
    end

    def priorities
      # Collapse multiple deadlines on one complaint and multiple cases on one
      # order before limiting either preview. Preserve the earliest missed time.
      visits = urgent("visits").select("DISTINCT ON (id) id, task_status, opened_at")
        .order(:id, :opened_at, :task_status)
      missed = urgent("missed").select(<<~SQL.squish).order(:id, :missed_at, :task_no)
        DISTINCT ON (id) id, task_no, response_late, feedback_late,
        LEAST(CASE WHEN response_late THEN respond_by END,
              CASE WHEN feedback_late THEN resolve_by END) AS missed_at
      SQL
      visit_rows = @orders.joins("JOIN (#{visits.to_sql}) visits ON visits.id = orders.id")
        .select("visits.task_status, visits.opened_at").order(:scheduled_at, :id)
      missed_rows = @orders.joins("JOIN (#{missed.to_sql}) missed ON missed.id = orders.id")
        .select("missed.task_no, missed.missed_at, missed.response_late, missed.feedback_late").order("missed.missed_at", :id)
      { "visits" => preview(visit_rows, 3), "missed" => preview(missed_rows, 3) }
    end

    def priority_count
      urgent("priority").distinct.count(:id)
    end

    private

    def preview(rows, limit)
      records = rows.select("orders.id, orders.order_no, orders.scheduled_at, orders.status,
        orders.snapshot->'item'->>'name' AS service_name, COUNT(*) OVER () AS row_count")
      items = records.limit(limit).readonly.to_a
      Preview.new(items.first&.row_count.to_i, items)
    end

    def projected
      OrderList.filter(@orders, status: nil, material: nil, now: @now)
    end

    def assigned_window(rows)
      rows.where(status: "pending_confirmation", scheduled_at: day.in_time_zone...(day + 2).in_time_zone,
        fulfillment_key: %w[dispatch expired invited review])
    end

    def undated(rows)
      rows.where(status: %w[coordinating pending_confirmation], scheduled_at: nil)
    end

    def today(rows)
      rows.where(scheduled_at: day.in_time_zone...day.tomorrow.in_time_zone, status: STAGES, payment_status: %w[paid covered])
    end

    # One appointment may have several outstanding arrival checks. Preserve
    # its count and only name a reason when it applies to the entire subset.
    def with_alerts(rows)
      visits = urgent("visits").group(:id).select(<<~SQL.squish)
        id AS visit_id, CASE WHEN MIN(task_status) = MAX(task_status)
          THEN MIN(task_status) ELSE 'multiple' END AS issue
      SQL
      rows.joins("LEFT JOIN (#{visits.to_sql}) visit_flags ON visit_flags.visit_id = orders.id")
    end

    def urgent(key)
      rows = Order.from(@tasks.priority_rows, :orders)
      case key
      when "visits" then rows.where(task_kind: "arrival")
      when "missed" then rows.where(task_kind: "complaint")
      else rows
      end
    end
  end
end
