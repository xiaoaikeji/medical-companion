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
