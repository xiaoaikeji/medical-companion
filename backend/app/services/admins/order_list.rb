module Admins
  # Read-only keys for the order list. Filter and render the same projection,
  # including when a deadline falls between the count and the page query.
  class OrderList
    ARRANGEMENTS = { "awaiting_time" => "待补时间", "dispatch" => "待平台派单", "invited" => "待人员接单",
      "expired" => "接单已超时", "review" => "待客服核实", "accepted" => "人员已接单" }.freeze
    STATES = Order::STATES.each_with_object({}) do |(key, label), states|
      states[key] = label
      states.merge!(ARRANGEMENTS) if key == "pending_confirmation"
    end.freeze
    GROUPS = { "materials" => "材料待办", "overdue" => "补交超时" }.freeze
    MATERIALS = GROUPS.merge(Appointments::Materials::LABELS).freeze

    REVIEWS = { "low" => "差评待跟进", "appeal" => "申诉待办理", "public" => "已公开", "checking" => "待检测", "rejected" => "检测异常", "hidden" => "已隐藏",
      "internal" => "内部评价" }.freeze

    def self.app_options(user_access)
      apps = user_access.apps.wechat_mini_programs.order(:id).select(:id, :nickname).to_a
      counts = apps.map(&:nickname).tally
      apps.to_h do |app|
        name = app.nickname.presence || "微信小程序"
        name = "#{name} · ##{app.id}" if app.nickname.blank? || counts[name].to_i > 1
        [ app.id, name ]
      end
    end

    def self.review_matches(key)
      case key
      when "low" then Review.following
      when "appeal" then Review.appealing
      when "public" then Review.published
      when "internal" then Review.where(direction: 2)
      when "checking" then Review.where(status: 0)
      when "rejected" then Review.where(status: 2)
      when "hidden" then Review.where(status: 3)
      end
    end

    COMPLAINTS = { "open" => "待跟进", "response" => "首次回应超时", "feedback" => "反馈超时",
      "closed" => "已结案", "withdrawn" => "已撤销" }.freeze

    def self.complaint(scope, key)
      return scope unless COMPLAINTS.key?(key)

      # Keep status and both deadlines on the same complaint, even if this
      # appointment has several. Stored timestamps share the same zone.
      tasks = <<~SQL.squish
        SELECT 1 FROM jsonb_each(CASE WHEN jsonb_typeof(orders.details->'complaints') = 'object'
          THEN orders.details->'complaints' ELSE '{}'::jsonb END) AS c(no, task)
        WHERE task->>'no' = no AND task->>'order_no' = orders.order_no
      SQL
      states = key.in?(%w[closed withdrawn]) ? [ key ] : Appointments::ComplaintCase::OPEN
      condition = "#{tasks} AND task->>'status' IN (:states)"
      if key == "response"
        condition += " AND task->>'first_reply_at' IS NULL AND task->>'respond_by' <= :now"
      elsif key == "feedback"
        condition += " AND task->>'feedback_at' IS NULL AND task->>'resolve_by' <= :now"
      end
      scope.where("EXISTS (#{condition})", states: states, now: Time.current.iso8601(6))
    end

    ARRIVAL = { "pending" => "异常签到待核实", "late" => "迟到待跟进", "absence" => "失联待处理",
      "conflict" => "开始冲突", "pass" => "用卡待核实", "cancelled" => "未履约待核对" }.freeze

    def self.arrival(scope, key)
      case key
      when "pending" then scope.where("details#>>'{fulfillment,state}' = 'pending'")
      when "late" then scope.where("details#>'{fulfillment,late_minutes}' > '0'::jsonb AND details#>'{fulfillment,late_review}' IS NULL")
      when "absence" then scope.where("details#>>'{fulfillment,absence,state}' = 'reported'")
      when "pass" then scope.where("details#>>'{fulfillment,pass_review}' IS NOT NULL")
      when "conflict" then scope.where("details#>>'{fulfillment,blocked}' IS NOT NULL")
      when "cancelled" then scope.where("details->'unfulfilled' IS NOT NULL")
      else scope
      end
    end

    CANCELLATIONS = { "checking" => "取消待核账", "party" => "责任待核实", "refund" => "退款待办理",
      "requested" => "退款待审核", "approved" => "已核准待出款", "processing" => "退款中", "verify" => "退款待核账",
      "failed" => "退款失败", "succeeded" => "已退款", "restore" => "退款权益待处理",
      "benefits" => "权益待返还", "closed" => "未付关闭", "compensation" => "补偿待审核", "compensated" => "补偿已到账",
      "declined" => "补偿已驳回" }.freeze

    def self.cancellation(scope, key)
      return scope unless key
      rows = scope.where("details->'cancellation' IS NOT NULL")
      case key
      when "compensation", "compensated", "declined"
        status = { "compensation" => "pending", "compensated" => "approved", "declined" => "rejected" }.fetch(key)
        rows.where(status: "cancelled").where("details#>'{fulfillment,compensations}' -> (details#>>'{cancellation,taker_user_id}') ->> 'status' = ?", status)
      when "checking" then rows.where("status = 'pending_payment' OR payment->>'issue' IS NOT NULL")
      when "verify"
        rows.where("EXISTS (SELECT 1 FROM jsonb_array_elements(refund->'items') item WHERE item->>'kind' = 'cancellation' AND item->>'issue' IS NOT NULL)")
      when "restore"
        rows.where("EXISTS (SELECT 1 FROM jsonb_array_elements(refund->'items') item WHERE item->>'kind' = 'cancellation' AND item->'follow_up' <> '{}'::jsonb)")
      when "requested", "approved", "processing", "failed", "succeeded"
        rows.where(status: "cancelled").where(<<~SQL.squish, key)
          (SELECT item->>'status' FROM jsonb_array_elements(refund->'items') WITH ORDINALITY AS entries(item, pos)
            WHERE item->>'kind' = 'cancellation' ORDER BY pos DESC LIMIT 1) = ?
        SQL
      when "party" then rows.where(status: "cancelled").where("details#>>'{cancellation,party}' = 'unknown'")
      when "refund" then rows.where(status: "cancelled").where("paid > refunded")
      when "benefits" then rows.where("details#>>'{unfulfilled,benefits_pending}' = 'true'")
      when "closed" then rows.where(payment_status: "closed").where("payment->>'issue' IS NULL")
      end
    end

    COMPLETIONS = { "waiting" => "待确认计时", "paused" => "确认已暂停", "interrupt" => "中断待核实",
      "partial" => "部分履约结案", "corrected" => "误触已更正",
      "service_refund" => "售后待审核", "pricing" => "待客服定额",
      "approved" => "核准待出款", "rejected" => "售后已驳回", "processing" => "售后退款中",
      "verify" => "退款待核账", "restore" => "权益待处理", "failed" => "售后退款失败",
      "benefits" => "权益待复核", "commission" => "待核佣金" }.freeze

    def self.completion(scope, key)
      state = { "service_refund" => "requested", "rejected" => "rejected", "restore" => "pending" }[key]
      rows = completion_cases(scope, key)
      return rows unless state
      rows.or(scope.where("details#>>'{benefit_review,state}' = ? OR details#>>'{redemption,state}' = ?", state, state))
    end

    def self.completion_cases(scope, key)
      case key
      when "verify", "restore"
        condition = key == "verify" ? "item->>'issue' IS NOT NULL" : "item->'follow_up' <> '{}'::jsonb"
        scope.where("EXISTS (SELECT 1 FROM jsonb_array_elements(refund->'items') AS item
          WHERE item->>'kind' = 'service' AND #{condition})")
      when "service_refund", "pricing", "approved", "rejected", "failed", "processing"
        pattern = { kind: "service", status: key.in?(%w[approved rejected failed processing]) ? key : "requested" }
        pattern[:suggestion] = { basis: { cash: { reason: "manual" } } } if key == "pricing"
        scope.where("refund->'items' @> ?::jsonb", [ pattern ].to_json)
      when "waiting" then scope.where(status: "pending_completion").where("details#>>'{fulfillment,completion_due_at}' IS NOT NULL")
      when "paused" then scope.where(status: "pending_completion").where("details#>>'{fulfillment,completion_remaining_seconds}' IS NOT NULL")
      when "interrupt" then scope.where(status: "pending_completion").where("details#>>'{fulfillment,state}' = 'interrupted'")
      when "partial" then scope.where("details#>>'{fulfillment,termination,result}' = 'partial'")
      when "corrected" then scope.where("details#>>'{fulfillment,termination,result}' = 'not_started'")
      when "benefits" then scope.where("details#>>'{benefits,state}' = 'pending'")
      when "commission" then scope.where("details#>>'{commission,status}' IN ('paused', 'review')")
      else scope
      end
    end

    EXTRAS = { "offer" => "待确认", "pending" => "待补款", "scheduled" => "已付待履行",
      "active" => "加时中", "ended" => "本段已结束", "review" => "待核实", "refund" => "待退费",
      "requested" => "退款待审", "approved" => "待出款", "rejected" => "已驳回", "processing" => "退款中",
      "verify" => "退款待核账", "restore" => "佣金待复核", "succeeded" => "已退款", "failed" => "退款失败", "completed" => "加时已完成", "closed" => "已关闭" }.freeze

    def self.by_segment(scope, children)
      scope.where("orders.id::text IN (?)", children.select("details->>'parent_order_id'"))
    end

    def self.overtime(scope, children, key)
      return scope unless key
      return scope.where("details->'overtime_offer' IS NOT NULL") if key == "offer"

      subset = children.supplements
      rows = if key == "review"
        subset.by_payment("review").or(subset.where("details->>'extension_state' = 'review' OR
          (details->>'partial' = 'true' AND details->'extra_review' IS NULL)"))
      elsif key == "completed"
        subset.where(status: "completed")
      elsif key == "refund"
        subset.where("refund_status = 'processing' OR (details->'extra_review' IS NOT NULL AND
          (details#>>'{extra_review,refund_due}' IS NULL OR (details#>>'{extra_review,refund_due}')::bigint > refunded))")
      elsif key.in?(%w[verify restore processing])
        condition = case key
        when "verify" then "r->>'issue' IS NOT NULL OR r->>'status' IN ('unknown','pending')"
        when "restore" then "r->'follow_up' <> '{}'::jsonb"
        when "processing" then "r->>'status' = 'processing' AND r->>'issue' IS NULL"
        end
        subset.where("EXISTS (SELECT 1 FROM jsonb_array_elements(refund->'items') r WHERE r->>'kind' = 'overtime' AND (#{condition}))")
      elsif key.in?(%w[requested approved rejected succeeded failed])
        subset.where("refund->'items' @> ?::jsonb", [ { kind: "overtime", status: key } ].to_json)
      else
        state = { "pending" => "pending_payment", "active" => "in_service", "closed" => "cancelled",
          "scheduled" => "scheduled", "ended" => "pending_completion" }.fetch(key)
        subset.where(status: state).where("details->>'extension_state' IS DISTINCT FROM 'review' AND details->'extra_review' IS NULL
          AND details->>'partial' IS DISTINCT FROM 'true' AND (payment->>'issue' IS NULL OR payment->>'issue' = 'processing')")
      end
      rows = rows.or(subset.where("details#>>'{commission,status}' IN ('paused', 'review')")) if key == "restore"
      result = by_segment(scope, rows)
      return result unless key == "review"

      result.or(scope.where("details->>'overtime_problem' IS NOT NULL"))
    end

    FOLLOW_UP = { "change" => "待核定方案", "reply" => "待下单人确认", "exit" => "退出待审",
      "refund" => "待核实全退", "manual" => "人工交接" }.freeze

    def self.follow_up(scope, key)
      case key
      when "change" then scope.where("details#>>'{change,state}' IN ('requested','review')")
      when "reply" then scope.where("details#>>'{change,state}' IN ('proposed','received')")
      when "exit" then scope.where("details#>>'{assignment,exit,status}' = 'pending'")
      when "refund" then scope.where("details#>>'{change,state}' = 'refund'")
      when "manual" then scope.where("details#>>'{assignment,handover,status}' = 'manual'")
      else scope
      end
    end

    CLEARED = <<~SQL.squish
      completed_at IS NULL AND details#>>'{fulfillment,ended_at}' IS NULL AND priced AND checkout IS NOT NULL
      AND payment_status IN ('paid', 'covered') AND payment->>'issue' IS NULL AND refund_status = 'none'
      AND refunded = 0 AND details->>'kind' IS DISTINCT FROM 'overtime' AS cleared
    SQL

    FULFILLMENT = <<~SQL.squish
      CASE
        WHEN status <> 'pending_confirmation' THEN status
        WHEN taker_id IS NOT NULL AND details#>>'{assignment,status}' = 'accepted' THEN 'accepted'
        WHEN NOT cleared THEN status
        WHEN scheduled_at IS NULL THEN CASE WHEN id IN (:waiting) THEN 'awaiting_time' ELSE status END
        WHEN taker_id IS NOT NULL AND details#>>'{assignment,status}' = 'invited'
          AND details#>'{assignment,invited_taker_id}' = to_jsonb(taker_id)
          AND NULLIF(details#>>'{assignment,attempt_no}', '') IS NOT NULL
          THEN CASE WHEN (details#>>'{assignment,deadline}')::timestamptz > :now THEN 'invited' ELSE 'expired' END
        WHEN taker_id IS NULL AND details#>>'{assignment,handoff}' IN ('dispatch', 'review')
          THEN details#>>'{assignment,handoff}'
        ELSE status
      END AS fulfillment_key
    SQL

    # Match the checklist to the current patient and location (OrderAccess::Facts#scope).
    MATERIAL = <<~SQL.squish
      CASE
        WHEN NOT cleared OR status NOT IN ('pending_confirmation', 'scheduled') THEN NULL
        WHEN details#>'{materials,scope}' = jsonb_build_array(id, user_id, patient_id, service_id,
          hospital_id, hospital_id, COALESCE(details->'location_revision', '0'::jsonb))
          THEN COALESCE(details#>>'{materials,progress}', 'unconfirmed')
        WHEN details->'materials' IS NOT NULL OR snapshot->'required_documents' IS DISTINCT FROM '[]'::jsonb
          OR snapshot->'requires_presence' IS DISTINCT FROM 'true'::jsonb THEN 'unconfirmed'
        ELSE 'none'
      END AS material_key
    SQL

    def self.filter(scope, status:, material:)
      now = Time.current
      waiting = Appointments::Scheduling.waiting(scope).select(:id)
      fulfillment = Arel.sql(FULFILLMENT, waiting: waiting.arel.ast, now: now)
      rows = Order.from(scope.select("orders.*", CLEARED), :orders)
      rows = Order.from(rows.select("orders.*", fulfillment, MATERIAL), :orders)
      overdue = Arel.sql(<<~SQL.squish, now: now)
        material_key IN ('missing', 'consent') AND (details#>>'{materials,due_at}')::timestamptz <= :now AS material_overdue
      SQL
      rows = Order.from(rows.select("orders.*", overdue), :orders)
      rows = rows.where(fulfillment_key: status) if status
      case material
      when nil then rows
      when "materials" then rows.where(material_key: %w[unconfirmed missing consent])
      when "overdue" then rows.where(material_overdue: true)
      else rows.where(material_key: material)
      end
    end
  end
end
