module Points
  # Aggregate only the requested page in one PostgreSQL snapshot. A revoke can
  # consume several different credits, so use allocations, not its source_id.
  class AccountPage
    def self.days = Points.policy.respond_to?(:expiring_days) ? Points.policy.expiring_days : 7

    def self.read(ids, now: Time.current)
      raise Denied unless Points.enabled?
      return {} if ids.empty?

      sql = <<~SQL
        WITH ops AS (
          SELECT id, user_id, kind, reference_id, allocation, created_at
          FROM point_operations WHERE user_id IN (:ids)
        ), usage AS (
          SELECT source_id AS id, -points AS spent, 0 AS held
          FROM points WHERE user_id IN (:ids) AND kind IN ('manual_sub','spend','expire')
          UNION ALL
          SELECT part.key::bigint, CASE WHEN kind = 'revoke' THEN part.value::bigint ELSE 0 END,
                 CASE WHEN kind = 'hold' THEN part.value::bigint ELSE 0 END
          FROM ops o CROSS JOIN LATERAL jsonb_each_text(o.allocation) part
          WHERE kind = 'revoke' OR (kind = 'hold' AND NOT EXISTS (
            SELECT 1 FROM ops s WHERE s.reference_id = o.id AND s.kind IN ('release','spend')
          ))
        ), lots AS (
          SELECT p.user_id, p.expires_at, COALESCE(u.held, 0) held,
                 GREATEST(0, LEAST(p.points, p.balance)) - COALESCE(u.spent + u.held, 0) free
          FROM points p LEFT JOIN (SELECT id, sum(spent) spent, sum(held) held FROM usage GROUP BY id) u ON u.id = p.id
          WHERE p.user_id IN (:ids) AND p.points > 0
        )
        SELECT users.id, users.points AS balance, latest.changed,
               COALESCE(sum(held), 0)::bigint AS held,
               COALESCE(sum(free) FILTER (WHERE expires_at <= :now), 0)::bigint AS due,
               COALESCE(sum(free) FILTER (WHERE expires_at > :now AND expires_at <= :cutoff), 0)::bigint AS soon,
               COALESCE(sum(free + held), 0)::bigint AS remaining
        FROM users LEFT JOIN lots ON users.id = lots.user_id
        LEFT JOIN (SELECT user_id, max(created_at) changed FROM ops GROUP BY user_id) latest ON latest.user_id = users.id
        WHERE users.id IN (:ids) GROUP BY users.id, latest.changed
      SQL
      query = User.sanitize_sql_array([ sql, { ids: ids, now: now, cutoff: now + days.days } ])
      User.connection.select_all(query).to_h do |row|
        raise Mismatch, "账号 ##{row['id']} 账实不符，请核对明细" unless row["remaining"] == [ row["balance"], 0 ].max

        row["available"] = Book.available(row["balance"], row["held"], row["due"])
        [ row["id"], row ]
      end
    end
  end
end
