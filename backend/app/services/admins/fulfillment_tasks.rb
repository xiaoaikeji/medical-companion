module Admins
  # Live projections for SharedTasks. Keep the same order, checklist and
  # invitation predicates as the order directory. No logs or old rounds.
  class FulfillmentTasks
    BOOKING = { "coordinate" => "预约协调", "dispatch" => "平台派单", "vacant" => "无人接单",
      "timeout" => "派单超时", "replace" => "申请换人", "reschedule" => "申请改期", "review" => "重新安排",
      "exit" => "申请退出", "reply" => "答复逾期" }.freeze
    ARRIVAL = { "late" => "人员迟到", "checkin" => "签到异常", "absence" => "用户失联", "materials" => "补交超时" }.freeze
    ISSUES = { "booking" => BOOKING, "arrival" => ARRIVAL }.freeze
    LABELS = BOOKING.merge(ARRIVAL).merge("leave" => "请假核对").freeze

    # Check current assignment and visit just as PatientOrders.facts and
    # fulfillment_scope do. The scheduled time in the scope is local ISO 8601.
    FACTS = <<~SQL.squish.freeze
      CROSS JOIN LATERAL (
        SELECT details->'assignment' AS a, details#>'{assignment,coordination}' AS proposal,
          details->'fulfillment' AS visit, details->'change' AS plan, details#>'{arrangement_history,-1}' AS event
      ) data
      CROSS JOIN LATERAL (
        SELECT status = 'coordinating' AND payment_status = 'unpaid' AND NOT priced AND paid = 0
            AND taker_id IS NULL AND a->'hold' IS NULL AS coordinating,
          cleared AND status IN ('pending_confirmation','scheduled') AND scheduled_at IS NOT NULL
            AND visit->>'started_at' IS NULL AND a->>'direct_pending' IS DISTINCT FROM 'true'
            AND plan->>'state' IS DISTINCT FROM 'refund' AS editable,
          cleared AND scheduled_at IS NOT NULL AND taker_id IS NOT NULL AND a->>'status' = 'accepted'
            AND a->>'accepted_at' IS NOT NULL AND a->'invited_taker_id' = to_jsonb(taker_id)
            AND a->>'taker_user_id' IS NOT NULL AND a->'taker_user_id' <> to_jsonb(user_id) AND NULLIF(a->>'attempt_no','') IS NOT NULL
            AND a->'accepted_scope' = jsonb_build_array(id, user_id, patient_id, service_id, hospital_id, hospital_id,
              COALESCE(details->'location_revision','0'::jsonb), taker_id, a->'taker_user_id', a->'attempt_no') AS accepted
      ) eligibility
      CROSS JOIN LATERAL (
        SELECT accepted AND visit->>'attempt_no' = a->>'attempt_no' AND visit->'taker_id' = to_jsonb(taker_id)
          AND visit->'scope' = (a->'accepted_scope' || jsonb_build_array(COALESCE(details->'arrangement_revision','0'::jsonb),
            visit#>'{scope,11}', area_id))
          AND (visit#>>'{scope,11}')::timestamptz = scheduled_at AS current_visit,
          plan->>'round' IS NOT DISTINCT FROM a->>'attempt_no' AND plan->>'prior_status' IS NOT DISTINCT FROM a->>'status'
            AND plan->>'current_id' IS NOT DISTINCT FROM taker_id::text
            AND plan->>'from_id' IS NOT DISTINCT FROM COALESCE(taker_id::text, a->>'previous_taker_id',
              proposal->>'taker_id', a->>'requested_taker_id')
            AND (plan->>'from_at')::timestamptz = scheduled_at AS current_plan
        OFFSET 0
      ) verified
    SQL

    # One next arrangement per order. An expired invitation and its subsequent
    # automatic withdrawal are the same work until the next arrangement.
    BOOKING_ISSUE = <<~SQL.squish.freeze
      CASE
        WHEN coordinating THEN CASE
          WHEN proposal->>'state' = 'waiting' THEN 'coordinate'
          WHEN proposal->>'state' = 'reselect' THEN 'review'
          WHEN proposal->>'state' = 'notified' AND proposal->>'notified_at' IS NOT NULL
            AND (proposal->>'reply_due_at')::timestamptz <= :now THEN 'reply' END
        WHEN editable THEN CASE
          WHEN fulfillment_key = 'expired' AND a->>'deadline' IS NOT NULL THEN 'timeout'
          WHEN a#>>'{exit,status}' = 'pending' THEN CASE WHEN accepted
            AND a#>>'{exit,attempt_no}' = a->>'attempt_no' THEN 'exit' END
          WHEN plan->>'state' IN ('proposed','received') THEN CASE WHEN current_plan
            AND plan->>'state' = 'received' AND (plan->>'due')::timestamptz <= :now THEN 'reply' END
          WHEN plan->>'state' = 'requested' AND plan->>'kind' IN ('replace','reschedule') THEN plan->>'kind'
          WHEN plan->>'state' = 'review' AND (taker_id IS NULL OR plan->>'round' = a->>'attempt_no') THEN 'review'
          WHEN fulfillment_key = 'review' OR (fulfillment_key = 'dispatch' AND a->>'requested_taker_id' IS NULL
            AND a->'coordination' IS NULL AND a->'hold' IS NULL AND checkout->>'worker_user_id' IS NULL
            AND (a->>'status' IS NULL OR a->>'status' IN ('withdrawn','declined'))) THEN CASE
              WHEN a->>'status' = 'withdrawn' AND a->>'reason' = 'timeout' AND a->>'attempt_no' IS NOT NULL
                AND a->>'ended_at' IS NOT NULL AND (a->>'deadline')::timestamptz <= :now THEN 'timeout'
              WHEN fulfillment_key = 'dispatch' AND a->>'status' IS NULL THEN 'dispatch'
              ELSE 'vacant' END
        END
      END
    SQL

    PROJECTION = <<~SQL.squish.freeze
      orders.id, orders.app_id, orders.order_no, work.kind AS task_kind, work.no AS task_no,
      work.issue AS task_status, work.opened AS opened_at, NULL::text AS respond_by, NULL::text AS resolve_by,
      false AS response_late, false AS feedback_late, work.section AS task_section, work.due AS deadline,
      NULL::bigint AS leave_person
    SQL
    # Keep PostgreSQL from inlining the entire order projection into each
    # column of VALUES (and repeating the waiting-order query for every use).
    CASES = <<~SQL.squish.freeze
      CROSS JOIN LATERAL (SELECT #{BOOKING_ISSUE} AS booking OFFSET 0) arrangement
      CROSS JOIN LATERAL (VALUES
        ('booking', booking,
          CASE WHEN booking IN ('timeout','exit','vacant') THEN a->>'attempt_no' END,
          CASE WHEN coordinating THEN COALESCE(proposal->>'updated_at', to_jsonb(created_at) #>> '{}')
            WHEN booking = 'timeout' THEN a->>'invited_at'
            WHEN booking = 'vacant' THEN a->>'ended_at'
            WHEN booking = 'exit' AND event->'exit' = a->'exit' AND event->>'action' = 'exit_requested'
              THEN event->>'recorded_at'
            WHEN booking <> 'exit' AND event->'change' = plan AND event->>'action' IN
              ('change_requested','change_received','change_expired','change_declined','exit_approved') THEN event->>'recorded_at' END,
          CASE WHEN coordinating THEN 'coordination'
            WHEN booking IN ('timeout','dispatch','vacant') AND fulfillment_key <> 'review' THEN 'dispatch'
            ELSE 'change' END,
          CASE WHEN booking = 'timeout' THEN a->>'deadline'
            WHEN booking = 'reply' THEN CASE WHEN coordinating THEN proposal->>'reply_due_at' ELSE plan->>'due' END END),
        ('arrival', CASE WHEN current_visit AND editable AND visit->>'state' = 'pending' THEN 'checkin' END,
          NULL, visit->>'submitted_at', 'fulfillment', NULL),
        ('arrival', CASE WHEN current_visit AND (editable OR (status = 'in_service' AND visit->>'started_at' IS NOT NULL))
          AND visit->>'checked_in_at' IS NOT NULL AND jsonb_typeof(visit->'late_minutes') = 'number'
          AND visit->'late_minutes' > '0'::jsonb
          AND visit->'late_review' IS NULL THEN 'late' END, NULL, visit->>'checked_in_at', 'fulfillment', NULL),
        ('arrival', CASE WHEN current_visit AND editable AND visit#>>'{absence,state}' = 'reported'
          AND visit#>>'{absence,at}' IS NOT NULL THEN 'absence' END,
          NULL, visit#>>'{absence,at}', 'fulfillment', NULL),
        ('arrival', CASE WHEN material_overdue THEN 'materials' END,
          NULL, details#>>'{materials,confirmed_at}', 'materials', details#>>'{materials,due_at}')
      ) AS work(kind, issue, no, opened, section, due)
    SQL

    def self.orders(scope, now)
      open = scope.where(status: %w[coordinating pending_confirmation scheduled in_service])
      projected = OrderList.filter(open, status: nil, material: nil, now: now)
      rows = Order.from(projected.offset(0), :orders)
      rows.joins(FACTS, Order.sanitize_sql_array([ CASES, { now: now } ])).where("work.issue IS NOT NULL").select(PROJECTION)
    end

    # The original leave page requires global access and every linked order,
    # including those already checked. Withdrawal does not settle pending items.
    def self.leaves(scope)
      requests = Taker.joins(<<~SQL.squish)
        CROSS JOIN LATERAL jsonb_array_elements(takers.profile#>'{schedule,leaves}') request
        CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(request->'items') = 'array'
          THEN request->'items' ELSE '[]'::jsonb END) item
      SQL
      visible = scope.where("orders.id = (linked->>'id')::bigint").select("1")
      requests = requests.where("jsonb_typeof(request->'items') = 'array' AND item->>'result' IS NULL AND request->>'no' ~ '^[0-9]{12}$'")
        .where("NOT EXISTS (SELECT FROM jsonb_array_elements(request->'items') linked WHERE NOT EXISTS (#{visible.to_sql}))")
        .select("takers.id AS person_id, request->>'no' AS no, request#>>'{history,0,at}' AS opened, (item->>'id')::bigint AS order_id")
      scope.joins("JOIN (#{requests.to_sql}) pending ON pending.order_id = orders.id").select(<<~SQL.squish)
        orders.id, orders.app_id, orders.order_no, 'leave' AS task_kind, pending.no AS task_no,
        'leave' AS task_status, pending.opened AS opened_at, NULL::text AS respond_by, NULL::text AS resolve_by,
        false AS response_late, false AS feedback_late, NULL::text AS task_section, NULL::text AS deadline,
        pending.person_id AS leave_person
      SQL
    end
  end
end
