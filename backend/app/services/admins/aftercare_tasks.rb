module Admins
  # Read the same applications the original handlers review. Execution, retry
  # and channel reconciliation are not a second opportunity to approve.
  class AftercareTasks
    REVIEWS = { "cancellation" => "取消退款", "full_refund" => "核实原单全退",
      "service" => "服务退款", "overtime" => "加时退款", "benefit" => "积分与券", "return" => "次卡退次",
      "purchase" => "购卡售后", "fee" => "会费售后" }.freeze

    def initialize(access)
      @access = access
      @orders = access.orders.appointments
    end

    def sources(filters)
      rows = []
      kind = filters[:desk]
      if kind.nil? || kind.in?(%w[all aftercare])
        rows.concat([ refunds, cancellations, benefits ])
        rows << returns if @access.review_cards?
        rows << purchases if @access.review_cards? && @access.review_memberships?
        rows << fees if @access.review_memberships?
        rows << full_refunds if filters[:issue].nil? || filters[:issue] == "full_refund"
      end
      rows << claims if kind.nil? || kind.in?(%w[all compensation])
      rows << levels(filters) if @access.review_memberships? && (kind.nil? || kind.in?(%w[all membership]))
      rows.compact
    end

    def self.purchases(access, unissued: false)
      return PassPurchase.none unless access.review_cards? && access.review_memberships?

      held = PassCard.joins(:holder).merge(access.users).select(:pass_purchase_id)
      scope = PassPurchase.joins(:user).merge(access.users).where(app_id: access.apps.wechat_mini_programs.select(:id))
      issued = scope.where(id: held)
      return issued unless unissued

      # Before a payment settles there may be no holder yet. Never widen
      # access to a purchase that already has a card or a different holder.
      pending = scope.where(state: %w[reserved closed]).where.not(payment_no: nil).where.not(id: PassCard.select(:pass_purchase_id))
      issued.or(pending)
    end

    # Progress has no app_id column value. The completed transaction, not
    # this user's current identities, identifies the originating app.
    def self.levels(access, filters)
      return MembershipRecord.none unless access.review_memberships?

      rows = MembershipRecord.joins(:user).merge(access.users).joins(<<~SQL.squish)
        JOIN membership_records original ON original.id = membership_records.parent_id
          AND original.user_id = membership_records.user_id AND original.state = 'completed'
          AND original.kind IN ('service','card','redemption')
        JOIN apps origin ON origin.appid = original.data->>'appid'
      SQL
      rows = rows.where(kind: "refund", state: "success").where("membership_records.data->'follow_up' = 'true'::jsonb")
        .where("origin.id IN (?)", access.apps.wechat_mini_programs.select(:id))
      rows = rows.where("origin.id = ?", filters[:app_id]) if filters[:app_id]
      if filters[:q]
        term = "%#{Order.sanitize_sql_like(filters[:q])}%"
        rows = rows.where("membership_records.number LIKE ? OR original.number LIKE ?", term, term)
      end
      rows
    end

    private

    # Source expressions below are constants only. No reasons, notes,
    # people or proof data are projected into the desk.
    def fields(table, issue, number, at, anchor, kind: "aftercare", target: "NULL", related: "NULL")
      business = table == "orders" ? "order_no" : "number"
      <<~SQL.squish
        #{table}.id, #{table}.app_id, #{table}.#{business} AS order_no, '#{kind}' AS task_kind,
        #{number} AS task_no, #{issue} AS task_status, #{at} AS opened_at,
        NULL::text AS respond_by, NULL::text AS resolve_by, FALSE AS response_late, FALSE AS feedback_late,
        #{anchor} AS task_section, NULL::text AS deadline, NULL::bigint AS leave_person,
        #{target}::bigint AS target_id, #{related}::text AS related_no, 1::bigint AS related_count
      SQL
    end

    def applications(scope, *kinds)
      table = scope.table_name
      scope.where("jsonb_typeof(#{table}.refund->'items') = 'array'").joins(<<~SQL.squish).where("item->>'kind' IN (?)", kinds)
        CROSS JOIN LATERAL (
          SELECT item, count(*) OVER (PARTITION BY item->>'refund_no') AS copies
          FROM jsonb_array_elements(CASE WHEN jsonb_typeof(#{table}.refund->'items') = 'array'
            THEN #{table}.refund->'items' ELSE '[]'::jsonb END) AS requests(item)
        ) request
      SQL
        .where(<<~SQL.squish)
          copies = 1 AND item->>'status' = 'requested' AND item->>'decision' = 'manual'
          AND item->>'requested_at' IS NOT NULL
          AND CASE item->>'kind'
            WHEN 'fee_exit' THEN #{table}.paid = 0 AND item->>'refund_no' ~ '^[0-9]{12}$'
            WHEN 'pass_benefit' THEN #{table}.paid = 0 AND item->>'refund_no' ~ '^benefit[.][0-9a-f]{24}$'
            ELSE #{table}.paid > 0 AND #{table}.payment_no IS NOT NULL AND item->>'refund_no' ~ '^[0-9]{20}$'
          END
          AND item->'applicant_id' = to_jsonb(#{table}.user_id)
          AND item->>'payment_no' IS NOT DISTINCT FROM #{table}.payment_no
          AND item->>'approval' IS NULL AND item->>'reviewer_id' IS NULL AND item->>'reviewed_at' IS NULL
          AND item->>'attempted' IS DISTINCT FROM 'true' AND item->>'issue' IS NULL AND item->>'refunded_at' IS NULL
        SQL
    end

    def refunds
      scope = @access.orders.where(payment_status: "paid")
        .joins(<<~SQL.squish)
          LEFT JOIN orders parent ON parent.id::text = orders.details->>'parent_order_id'
            AND parent.user_id = orders.user_id AND parent.app_id = orders.app_id
            AND parent.patient_id = orders.patient_id AND orders.details->>'kind' = 'overtime'
            AND parent.details->>'kind' IS DISTINCT FROM 'overtime'
        SQL
      applications(scope, "service", "overtime").where(<<~SQL.squish)
        (item->>'kind' = 'service' AND orders.details->>'kind' IS DISTINCT FROM 'overtime'
          AND orders.status IN ('pending_completion','completed'))
        OR (item->>'kind' = 'overtime' AND parent.id IS NOT NULL AND (
          (orders.status IN ('pending_completion','completed') AND orders.status = parent.status)
          OR (orders.status = 'cancelled' AND orders.details#>>'{extra_review,decision}' = 'unused'
            AND orders.details#>>'{extra_review,number}' = orders.order_no
            AND orders.details#>>'{extra_review,payment_no}' = orders.payment_no
            AND orders.details#>'{extra_review,refund_due}' = to_jsonb(orders.paid))))
      SQL
        .select(fields("orders", "item->>'kind'", "item->>'refund_no'", "item->>'requested_at'",
          "(CASE WHEN item->>'kind' = 'service' THEN 'service' ELSE 'extra' END) || '-refund-' || (item->>'refund_no')",
          target: "parent.id", related: "parent.order_no"))
    end

    def cancelled
      @orders.where(status: "cancelled").where("details#>>'{cancellation,closed_at}' IS NOT NULL")
    end

    # Only the most recent cancellation request can still be handled.
    def latest_refund(scope)
      scope.joins(<<~SQL.squish)
        CROSS JOIN LATERAL (
          SELECT item FROM jsonb_array_elements(CASE WHEN jsonb_typeof(refund->'items') = 'array'
            THEN refund->'items' ELSE '[]'::jsonb END) WITH ORDINALITY AS requests(item, pos)
          WHERE item->>'kind' = 'cancellation' ORDER BY pos DESC LIMIT 1
        ) recent
      SQL
        .where(<<~SQL.squish)
          item->>'refund_no' ~ '^[0-9]{20}$' AND item->>'payment_no' = orders.payment_no
          AND item->>'attempted' IS DISTINCT FROM 'true' AND item->>'issue' IS NULL
        SQL
    end

    def cancellations
      latest_refund(cancelled).where(<<~SQL.squish)
          item->>'status' = 'requested' AND item->>'decision' = 'manual'
          AND item->>'approval' IS NULL AND item->>'reviewed_at' IS NULL AND item->>'reviewer_id' IS NULL
        SQL
        .select(fields("orders", "'cancellation'", "item->>'refund_no'",
          "COALESCE(item->>'requested_at', details#>>'{cancellation,closed_at}')", "'cancellation'"))
    end

    def original_claims
      cancelled.joins(<<~SQL.squish)
        CROSS JOIN LATERAL (SELECT details->'cancellation' AS facts) cancellation
        CROSS JOIN LATERAL (SELECT details#>'{fulfillment,compensations}'->(facts->>'taker_user_id') AS claim) compensation
      SQL
        .where(<<~SQL.squish)
          claim->'user_id' = facts->'taker_user_id' AND claim->'taker_id' = facts->'taker_id'
          AND claim->'attempt_no' = facts->'attempt_no' AND claim->>'requested_at' IS NOT NULL
          AND jsonb_typeof(claim->'attachment_ids') = 'array' AND claim->'attachment_ids' <> '[]'::jsonb
        SQL
    end

    # An automatic plan may already have been approved before the claim.
    # Reuse the signed confirmation check, and discard stale versions.
    def full_refunds
      candidates = latest_refund(original_claims)
        .where("item->>'decision' = 'auto_service' AND item->>'status' = 'approved'")
      keys = candidates.select(:id, :lock_version, :details, :refund, :payment_no).filter_map do |order|
        [ order.id, order.lock_version ] unless Appointments::CompensationReview.confirmation_visible?(order)
      end
      return if keys.empty?

      candidates.where([ :id, :lock_version ] => keys)
        .select(fields("orders", "'full_refund'", "item->>'refund_no'", "claim->>'requested_at'", "'compensation'"))
    end

    def claims
      original_claims.where("claim->>'status' = 'pending' AND claim->>'reviewer_id' IS NULL")
        .select(fields("orders", "'claim'", "NULL::text", "claim->>'requested_at'", "'compensation'", kind: "compensation"))
    end

    def benefits
      rows = @orders.where("details#>>'{benefit_review,state}' = 'requested'")
        .joins("CROSS JOIN LATERAL (SELECT details#>'{benefit_review,items,-1}' AS item) current_request")
      rights(rows, "BR", "benefit")
    end

    def returns
      rows = @orders.where("details#>>'{redemption,state}' = 'requested'")
        .joins("CROSS JOIN LATERAL (SELECT details#>'{redemption,items,-1}' AS item) current_request")
      rows = rights(rows, "PR", "return").where(<<~SQL.squish)
        item->'entry_id' = details#>'{fulfillment,pass_entry_id}' AND EXISTS (
          SELECT 1 FROM pass_cards WHERE pass_cards.id::text = item->>'card_id' AND pass_cards.holder_id = orders.user_id
        )
      SQL
      @access.review_memberships? ? rows : rows.where("item->>'progress' IS DISTINCT FROM 'true'")
    end

    def rights(rows, prefix, issue)
      rows.where(status: "completed", payment_status: "covered", paid: 0).where.not(completed_at: nil)
        .where(<<~SQL.squish, prefix: "^#{prefix}")
          item->>'status' = 'requested' AND item->>'approval' IS NULL AND item->>'reviewed_at' IS NULL
          AND item->'applicant_id' = to_jsonb(orders.user_id) AND item->>'order_no' = orders.order_no
          AND item->>'number' ~ (:prefix || orders.id || 'X[0-9a-f]{14}$') AND item->>'requested_at' IS NOT NULL
        SQL
        .select(fields("orders", "'#{issue}'", "item->>'number'", "item->>'requested_at'", "'#{issue}-' || (item->>'number')"))
    end

    def purchases
      applications(self.class.purchases(@access).where(state: %w[paid retired]), "pass", "pass_benefit")
        .select(fields("pass_purchases", "'purchase'", "item->>'refund_no'", "item->>'requested_at'",
          "'pass-refund-' || (item->>'refund_no')"))
    end

    def fees
      scope = MembershipRecord.fees.where(state: %w[active ended reconcile]).joins(:user).merge(@access.users).where(app_id: @access.apps.wechat_mini_programs.select(:id))
      applications(scope, "fee", "fee_exit")
        .select(fields("membership_records", "'fee'", "item->>'refund_no'", "item->>'requested_at'",
          "'fee-refund-' || (item->>'refund_no')", target: "membership_records.user_id"))
    end

    # Filter before grouping, so even a match on the second transaction
    # opens the correct account at the matching review.
    def levels(filters)
      self.class.levels(@access, filters).group("membership_records.user_id").select(<<~SQL.squish)
        MIN(membership_records.id) AS id,
        CASE WHEN MIN(origin.id) = MAX(origin.id) THEN MIN(origin.id) END AS app_id,
        (array_agg(original.number ORDER BY membership_records.id))[1] AS order_no, 'membership' AS task_kind,
        (array_agg(membership_records.number ORDER BY membership_records.id))[1] AS task_no,
        'level' AS task_status, to_jsonb(MIN(membership_records.updated_at))#>>'{}' AS opened_at,
        NULL::text AS respond_by, NULL::text AS resolve_by, FALSE AS response_late, FALSE AS feedback_late,
        'membership-review-' || MIN(membership_records.id) AS task_section, NULL::text AS deadline,
        NULL::bigint AS leave_person, membership_records.user_id AS target_id, NULL::text AS related_no, COUNT(*) AS related_count
      SQL
    end
  end
end
