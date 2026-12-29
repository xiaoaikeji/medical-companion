module Admins
  # Expand only the original appointment's live cases. Order ID is not a
  # task ID: one order can have several complaints and both review directions.
  class SharedTasks
    KINDS = { "complaint" => "订单投诉", "low" => "差评跟进", "appeal" => "评价申诉",
      "booking" => "预约安排", "arrival" => "到场与材料", "leave" => "请假核对",
      "aftercare" => "售后审核", "compensation" => "补偿申请", "membership" => "会员复核" }
      .merge(ReceiptTasks::KINDS).merge("notice" => "重要提醒").freeze
    ISSUES = FulfillmentTasks::ISSUES.merge("aftercare" => AftercareTasks::REVIEWS).merge(ReceiptTasks::ISSUES)
      .merge("notice" => BuyerNoticeTasks::ISSUES).freeze
    DELAYS = { "overdue" => "已超时", "response" => "首次回应超时", "feedback" => "反馈超时" }.freeze

    # Only identifiers and timing reach the caller. An appeal and follow-up
    # on the same review are independent, even after an edit or privacy hold.
    CASES = <<~SQL.squish.freeze
      CROSS JOIN LATERAL (
        SELECT 'complaint' AS kind, c.no, c.item
        FROM jsonb_each(CASE WHEN jsonb_typeof(orders.details->'complaints') = 'object'
          THEN orders.details->'complaints' ELSE '{}'::jsonb END) AS c(no, item)
        WHERE c.no ~ '^[0-9]{12}$' AND c.item->>'no' = c.no AND c.item->>'order_no' = orders.order_no
          AND c.item->'buyer_id' = to_jsonb(orders.user_id) AND jsonb_typeof(c.item->'events') = 'array'
        UNION ALL
        SELECT r.kind, r.no, r.item
        FROM reviews
        CROSS JOIN LATERAL (
          SELECT 'low' AS kind, reviews.id::text AS no, #{Review::CONTROL}->'follow_up' AS item
          UNION ALL
          SELECT 'appeal', a.no, a.item
          FROM jsonb_each(#{Review::CONTROL}->'appeals') AS a(no, item)
          WHERE reviews.direction = 1 AND a.no ~ '^[0-9]{12}$' AND a.item->>'no' = a.no
        ) AS r
        WHERE reviews.order_id = orders.id AND orders.completed_at IS NOT NULL
      ) AS work
    SQL

    def self.kinds(access)
      kinds = KINDS.dup
      kinds.delete("leave") unless Appointments::Leave.permitted?(access)
      kinds.delete("membership") unless access.review_memberships?
      kinds
    end

    def self.filters(params)
      kind = params[:desk].presence_in(KINDS.keys) || "all"
      issue = params[:issue].presence_in(ISSUES.fetch(kind, {}).keys)
      { desk: kind, issue: issue, delay: (params[:delay].presence_in(DELAYS.keys) if kind == "complaint") }.compact
    end

    def self.context(params)
      filters(params).merge(q: params.permit(:q)[:q]&.strip&.first(100).presence,
        app_id: params[:app_id].to_s[/\A[1-9]\d{0,17}\z/], page: params[:page].to_s[/\A[1-9]\d{0,8}\z/]).compact
    end

    def initialize(access, now = Time.current)
      raise Patients::Denied unless access.coordinate_orders?

      # One request clock for both timers, the count and every row on the page.
      fields = Arel.sql(<<~SQL.squish, now: now.iso8601(6))
        orders.id, orders.app_id, orders.order_no, work.kind AS task_kind, work.no AS task_no,
        work.item->>'status' AS task_status, work.item->>'submitted_at' AS opened_at,
        CASE WHEN work.item->>'first_reply_at' IS NULL THEN work.item->>'respond_by' END AS respond_by,
        CASE WHEN work.item->>'feedback_at' IS NULL THEN work.item->>'resolve_by' END AS resolve_by,
        (work.item->>'first_reply_at' IS NULL AND work.item->>'respond_by' <= :now) IS TRUE AS response_late,
        (work.item->>'feedback_at' IS NULL AND work.item->>'resolve_by' <= :now) IS TRUE AS feedback_late,
        NULL::text AS task_section, NULL::text AS deadline, NULL::bigint AS leave_person
      SQL
      scope = access.orders.appointments
      rows = scope.where("orders.details ?| ARRAY['complaints','review_controls']")
        .joins(CASES).where("work.item->>'status' IN (?)", Appointments::ComplaintCase::OPEN).select(fields)
      sources = [ rows, FulfillmentTasks.orders(scope, now) ]
      sources << FulfillmentTasks.leaves(scope) if Appointments::Leave.permitted?(access)
      @original = Order.with(task_rows: sources).from("task_rows AS orders")
        .select("orders.*, NULL::bigint AS target_id, NULL::text AS related_no, 1::bigint AS related_count")
      @aftercare = AftercareTasks.new(access)
      @receipts = ReceiptTasks.new(access, now)
      @notices = BuyerNoticeTasks.new(access)
    end

    # The dashboard links to original orders, never receipts or membership IDs.
    # Reuse the same live visit predicates and complaint clock as the task list.
    def priority_rows
      @original.where(task_kind: "arrival", task_status: %w[late checkin absence])
        .or(@original.where(task_kind: "complaint").where("response_late OR feedback_late"))
    end

    def summary
      totals = KINDS.keys.index_with(0).merge("overdue" => 0)
      cases({}).group(:task_kind, :response_late, :feedback_late).count.each do |(kind, response, feedback), count|
        totals[kind] += count
        totals["overdue"] += count if response || feedback
      end
      totals
    end

    def list(filters)
      rows = cases(filters).where(filters.slice(:app_id))
      rows = rows.where(task_kind: filters[:desk]) unless filters[:desk] == "all"
      rows = rows.where(task_status: filters[:issue]) if filters[:issue]
      case filters[:delay]
      when "response" then rows = rows.where(response_late: true)
      when "feedback" then rows = rows.where(feedback_late: true)
      when "overdue" then rows = rows.where("response_late OR feedback_late")
      end
      if filters[:q]
        term = "%#{Order.sanitize_sql_like(filters[:q])}%"
        rows = rows.where("order_no LIKE :term OR task_no LIKE :term OR related_no LIKE :term", term: term)
      end
      rows.order(Arel.sql("(response_late OR feedback_late) DESC, opened_at::timestamptz, id, task_kind, task_no, task_status, leave_person"))
    end

    private

    def cases(filters)
      rows = []
      unless filters[:desk] == "notice" || ReceiptTasks::KINDS.key?(filters[:desk])
        active = [ @original, *@aftercare.sources(filters) ]
        rows << Order.with(active_cases: active).from("active_cases AS orders").select("orders.*, NULL::text AS task_progress")
      end
      rows << @notices.rows(filters: filters) if filters[:desk].in?([ nil, "all", "notice" ])
      rows << Order.from(@receipts.rows, :orders) if rows.empty? || filters[:desk].in?([ nil, "all" ])
      Order.with(desk_cases: rows).from("desk_cases AS orders").readonly
    end
  end
end
