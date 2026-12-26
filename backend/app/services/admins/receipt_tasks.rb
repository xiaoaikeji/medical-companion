module Admins
  # Project the original receipts, never the notification or job state. A
  # payment and each of its refunds have independent evidence and lifetimes.
  class ReceiptTasks
    KINDS = { "collections" => "收款核实", "refunds" => "退款跟进", "remedies" => "权益与差异" }.freeze
    CHARGES = { "service" => "预约收款", "overtime" => "加时补款", "purchase" => "购卡收款", "fee" => "会费收款" }.freeze
    REFUNDS = AftercareTasks::REVIEWS.slice("cancellation", "service", "overtime", "purchase", "fee").freeze
    ISSUES = { "collections" => CHARGES, "refunds" => REFUNDS, "remedies" => REFUNDS.merge("benefit" => "积分与券") }.freeze
    STATES = { "query" => "付款结果待确认", "closing" => "关单待核实", "check" => "收款待核账", "extension" => "加时待核实",
      "gap" => "待补退", "qualification" => "资格待核实", "unknown" => "退款结果待确认", "verify" => "退款待核账", "blocked" => "出款待核实",
      "reapply" => "退款已终止", "difference" => "差异待复查", "restore" => "权益待补办", "level" => "资格待补办" }.freeze

    def initialize(access, now)
      @access, @now = access, now
    end

    def rows
      sources = [ orders ]
      sources << purchases if @access.review_cards? && @access.review_memberships?
      sources << fees if @access.review_memberships?
      project(sources)
    end

    # Without a card there is no holder to authorize. Limit this extra
    # read-only entry to an actual, still open payment check.
    def purchase_checks
      Order.from(project([ purchases ]), :orders).where(task_kind: "collections").select(:id)
    end

    private

    def project(sources)
      Order.with(receipts: sources).from("receipts AS origin").joins(CASES)
        .where("work.progress IS NOT NULL").select(<<~SQL.squish)
          origin.id, origin.app_id, origin.order_no, work.kind AS task_kind, work.number AS task_no,
          work.source AS task_status, work.opened_at, NULL::text AS respond_by, NULL::text AS resolve_by,
          FALSE AS response_late, FALSE AS feedback_late, work.section AS task_section,
          NULL::text AS deadline, NULL::bigint AS leave_person, origin.target_id, origin.related_no,
          1::bigint AS related_count, work.progress AS task_progress
        SQL
    end

    # Only a linked, attempted payment can be overdue. A live checkout,
    # an unattempted reservation and a rejected prepay are not exceptions.
    def orders
      @access.orders.joins(<<~SQL.squish)
        LEFT JOIN orders parent ON orders.details->>'kind' = 'overtime'
          AND parent.id::text = orders.details->>'parent_order_id'
          AND parent.details->>'kind' IS DISTINCT FROM 'overtime'
          AND parent.user_id = orders.user_id AND parent.app_id = orders.app_id AND parent.patient_id = orders.patient_id
      SQL
        .where("orders.details->>'kind' IS DISTINCT FROM 'overtime' OR parent.id IS NOT NULL")
        .where(<<~SQL.squish)
          orders.details#>>'{benefit_review,state}' = 'pending' OR
          (orders.payment_no IS NOT NULL AND (orders.status = 'pending_payment' OR orders.payment->>'issue' IS NOT NULL
            OR orders.refund->'items' <> '[]'::jsonb OR orders.details ?| ARRAY['extension_state','extra_review','unfulfilled']
            OR orders.details#>'{fulfillment,termination}' IS NOT NULL))
        SQL
        .select(Arel.sql(<<~SQL.squish, now: @now))
          orders.id, orders.app_id, orders.user_id, orders.order_no, orders.payment_no, orders.payment,
          orders.refund, orders.paid, orders.refunded, orders.details, orders.status AS state,
          orders.status = 'pending_payment' AS waiting, orders.expires_at <= :now AS expired,
          orders.updated_at, parent.id AS target_id, parent.order_no AS related_no,
          CASE WHEN parent.id IS NULL THEN 'service' ELSE 'overtime' END AS source
        SQL
    end

    def purchases
      AftercareTasks.purchases(@access, unissued: true).select(Arel.sql(<<~SQL.squish, now: @now))
        pass_purchases.id, app_id, user_id, number AS order_no, payment_no, payment, refund, paid, refunded, '{}'::jsonb AS details,
        state, state = 'reserved' AS waiting, CASE WHEN state = 'reserved' AND payment->>'prepay_attempted' = 'true'
          THEN (snapshot->>'payment_deadline')::timestamptz <= :now END AS expired,
        pass_purchases.updated_at, NULL::bigint AS target_id, NULL::text AS related_no, 'purchase' AS source
      SQL
    end

    def fees
      MembershipRecord.fees.joins(:user).merge(@access.users).where(app_id: @access.apps.wechat_mini_programs.select(:id))
        .select(Arel.sql(<<~SQL.squish, now: @now))
          membership_records.id, app_id, user_id, number, payment_no, payment, refund, paid, refunded, '{}'::jsonb,
          state, state = 'paying', expires_at <= :now, membership_records.updated_at, user_id, NULL::text, 'fee'
        SQL
    end

    # One row per application. A conflicting receipt takes priority over
    # reapplication and restoration. Processing alone has no invented SLA.
    RECEIPT = <<~SQL.squish.freeze
      SELECT 'collections' AS kind, origin.source, origin.payment_no AS number,
        to_jsonb(origin.updated_at)#>>'{}' AS opened_at,
        CASE origin.source WHEN 'overtime' THEN 'extra-' || origin.id WHEN 'purchase' THEN 'pass-payment'
          WHEN 'fee' THEN 'fee-' || origin.id ELSE 'amount' END AS section,
        CASE
          WHEN origin.payment->>'issue' = 'unknown' THEN 'query'
          WHEN origin.payment->>'issue' = 'closing' THEN 'closing'
          WHEN origin.payment->>'issue' IN ('invalid','benefits','conflict','cash','time','late','state') THEN 'check'
          WHEN origin.waiting AND origin.payment->>'prepay_attempted' = 'true'
            AND origin.payment->>'prepay_outcome' IS DISTINCT FROM 'rejected'
            AND (origin.expired OR origin.payment->>'closing' = 'true'
              OR origin.payment->>'prepay_outcome' = 'unknown')
            THEN CASE WHEN origin.payment->>'closing' = 'true' THEN 'closing' ELSE 'query' END
          WHEN origin.source = 'overtime' AND origin.state = 'scheduled' AND origin.paid > 0
            AND origin.details->>'extension_state' = 'review' AND origin.details->'extra_review' IS NULL THEN 'extension'
          WHEN origin.source = 'fee' AND origin.state = 'reconcile' AND origin.paid > origin.refunded
            AND origin.payment->>'verified' = 'true' AND NOT EXISTS (
              SELECT 1 FROM jsonb_array_elements(items) r WHERE r->>'status' NOT IN ('rejected','succeeded')
                OR r->>'issue' IS NOT NULL OR r->'follow_up' <> '{}'::jsonb
            ) THEN 'qualification'
        END AS progress
      WHERE origin.payment_no ~ '^[0-9]{20}$'
    SQL

    REFUND = <<~SQL.squish.freeze
      SELECT CASE WHEN progress IN ('level','difference','restore') THEN 'remedies' ELSE 'refunds' END,
        CASE WHEN r->>'kind' = 'cancellation' THEN 'cancellation' ELSE origin.source END, r->>'refund_no',
        COALESCE(r->>'verified_at', r->>'attempted_at', r->>'reviewed_at', r->>'requested_at'),
        CASE origin.source WHEN 'fee' THEN 'fee-refund-' || (r->>'refund_no')
          WHEN 'purchase' THEN 'pass-refund-' || (r->>'refund_no')
          WHEN 'overtime' THEN 'extra-refund-' || (r->>'refund_no')
          WHEN 'service' THEN CASE
            WHEN r->>'kind' = 'service' THEN 'service-refund-' || (r->>'refund_no')
            WHEN pos <> latest THEN 'cancel-refund-' || (r->>'refund_no') ELSE 'cancellation' END
        END, progress
      FROM (
        SELECT r, pos, COUNT(*) OVER (PARTITION BY r->>'refund_no') AS copies,
          MAX(pos) FILTER (WHERE r->>'kind' = 'cancellation') OVER () AS latest,
          SUM(CASE WHEN r->>'status' IN ('requested','approved','processing','unknown','pending')
            AND jsonb_typeof(r->'amount_cents') = 'number' THEN (r->>'amount_cents')::numeric ELSE 0 END) OVER () AS reserved,
          BOOL_OR(r->>'status' IN ('requested','approved','processing','unknown','pending')) OVER () AS occupied,
          BOOL_OR(r->>'issue' IS NOT NULL OR r->>'status' IN ('processing','unknown','pending')) OVER () AS uncertain
        FROM jsonb_array_elements(items) WITH ORDINALITY AS expanded(r,pos)
      ) applications
      CROSS JOIN LATERAL (
        SELECT CASE
          WHEN r->>'issue' = 'blocked' AND r->>'status' = 'approved' THEN 'blocked'
          WHEN r->>'issue' = 'unknown' OR r->>'status' IN ('unknown','pending') THEN 'unknown'
          WHEN r->>'issue' IS NOT NULL THEN 'verify'
          WHEN r->>'status' = 'succeeded' AND r->'approval' IS NOT NULL
            AND (r->>'kind' IN ('pass_benefit','fee_exit') OR
              (r->>'channel_state' = 'SUCCESS' AND r->>'verified_at' IS NOT NULL AND r->>'channel_refund_no' <> ''))
            AND jsonb_typeof(r->'follow_up') = 'object'
            AND r->'follow_up' <> '{}'::jsonb THEN CASE
              WHEN origin.source = 'fee' THEN 'level'
              WHEN origin.source = 'overtime' OR r->'follow_up' ?| ARRAY['commission','level','progress'] THEN 'difference'
              ELSE 'restore' END
          WHEN r->>'status' = 'failed' AND r->>'channel_state' = 'CLOSED' AND r->>'verified_at' IS NOT NULL
            AND r->'approval' IS NOT NULL AND r->>'transaction_no' = origin.payment->>'transaction_no'
            AND r->>'channel_refund_no' <> '' AND r->>'attempted' = 'true' AND r->>'refunded_at' IS NULL
            AND COALESCE(r->>'payer_refund_cents','0') = '0' AND origin.payment->>'issue' IS NULL
            AND NOT uncertain AND jsonb_typeof(r->'amount_cents') = 'number'
            AND r->'amount_cents' > '0'::jsonb AND r->'amount_cents' <= to_jsonb(origin.paid - origin.refunded - reserved)
            AND (origin.source NOT IN ('purchase','fee') OR NOT occupied)
            AND (r->>'kind' <> 'cancellation' OR (pos = latest AND r->>'failure_reason' <> ''))
            AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(items) later
              WHERE later->>'previous_refund_no' = r->>'refund_no') THEN 'reapply'
        END AS progress
      ) result
      WHERE copies = 1 AND r->>'status' IN ('approved','processing','unknown','pending','failed','succeeded')
        AND (r->>'kind' = 'cancellation' OR r->'applicant_id' = to_jsonb(origin.user_id))
        AND CASE origin.source
          WHEN 'service' THEN (r->>'kind' = 'service' OR (r->>'kind' = 'cancellation'
            AND origin.state = 'cancelled' AND origin.details#>>'{cancellation,closed_at}' IS NOT NULL))
          WHEN 'overtime' THEN r->>'kind' = 'overtime'
          WHEN 'purchase' THEN r->>'kind' IN ('pass','pass_benefit')
          WHEN 'fee' THEN r->>'kind' IN ('fee','fee_exit') END
        AND r->>'payment_no' IS NOT DISTINCT FROM origin.payment_no
        AND CASE r->>'kind'
          WHEN 'fee_exit' THEN origin.paid = 0 AND r->>'refund_no' ~ '^[0-9]{12}$'
          WHEN 'pass_benefit' THEN origin.paid = 0 AND r->>'refund_no' ~ '^benefit[.][0-9a-f]{24}$'
          ELSE origin.paid > 0 AND origin.payment_no IS NOT NULL AND r->>'refund_no' ~ '^[0-9]{20}$'
            AND (r->>'attempted' = 'true' OR (r->>'status' = 'approved' AND r->>'issue' IN ('blocked','mismatch')))
        END
    SQL

    # Only a recorded finding sets a target. A remaining refundable
    # balance alone never proves that another refund is due.
    REMAINING = <<~SQL.squish.freeze
      SELECT 'refunds', CASE WHEN origin.source = 'service' AND origin.state = 'cancelled'
          THEN 'cancellation' ELSE origin.source END, NULL::text, to_jsonb(origin.updated_at)#>>'{}',
        CASE WHEN origin.source = 'overtime' THEN 'extra-' || origin.id
          WHEN origin.state = 'cancelled' THEN 'fulfillment' ELSE 'completion' END, 'gap'
      FROM (
        SELECT origin.details#>'{fulfillment,termination}' AS term, origin.details->'extra_review' AS extra,
          origin.details->'unfulfilled' AS stopped
      ) finding
      CROSS JOIN LATERAL (
        SELECT CASE
          WHEN origin.source = 'service' AND origin.state = 'completed' AND term->>'result' = 'partial'
            AND term->>'reviewer_id' IS NOT NULL THEN term->'refund_target'
          WHEN origin.source = 'service' AND origin.state = 'cancelled' AND items = '[]'::jsonb
            AND stopped->>'at' IS NOT NULL AND stopped->'refund_due' = to_jsonb(origin.paid) THEN stopped->'refund_due'
          WHEN origin.source = 'overtime' AND extra->>'payment_no' = origin.payment_no
            AND extra->>'number' = origin.order_no AND extra->>'admin_id' IS NOT NULL THEN CASE
              WHEN extra->>'decision' = 'unused' AND origin.state = 'cancelled' THEN extra->'refund_due'
              WHEN extra->>'decision' = 'partial' AND origin.state IN ('pending_completion','completed')
                AND extra->'finding' IS NOT NULL THEN extra->'refund_target' END
        END AS target
      ) evidence
      WHERE origin.payment->>'issue' IS NULL AND origin.payment->>'trade_state' = 'SUCCESS'
        AND origin.payment->'paid_cents' = to_jsonb(origin.paid) AND origin.payment->>'transaction_no' <> ''
        AND jsonb_typeof(target) = 'number' AND target > to_jsonb(origin.refunded) AND target <= to_jsonb(origin.paid)
        AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(items) past
          WHERE past->>'status' IS DISTINCT FROM 'succeeded' OR past->>'issue' IS NOT NULL OR past->'follow_up' <> '{}'::jsonb)
    SQL

    BENEFITS = <<~SQL.squish.freeze
      SELECT 'remedies','benefit',item->>'number',item->>'reviewed_at','benefit-' || (item->>'number'),'restore'
      FROM (SELECT origin.details#>'{benefit_review,items,-1}' AS item) benefit
      WHERE origin.source = 'service' AND origin.state = 'completed' AND origin.paid = 0
        AND origin.details#>>'{benefit_review,state}' = 'pending' AND item->>'status' = 'pending'
        AND item->>'number' ~ ('^BR' || origin.id || 'X[0-9a-f]{14}$')
        AND item->>'order_no' = origin.order_no AND item->'applicant_id' = to_jsonb(origin.user_id)
        AND item->'approval' IS NOT NULL AND jsonb_typeof(item->'follow_up') = 'object' AND item->'follow_up' <> '{}'::jsonb
    SQL

    CASES = <<~SQL.squish.freeze
      CROSS JOIN LATERAL (
        SELECT CASE WHEN jsonb_typeof(origin.refund->'items') = 'array'
          THEN origin.refund->'items' ELSE '[]'::jsonb END AS items
      ) ledger
      CROSS JOIN LATERAL (
        #{RECEIPT} UNION ALL #{REFUND} UNION ALL #{REMAINING} UNION ALL #{BENEFITS}
      ) work
    SQL
  end
end
