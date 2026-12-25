class AddCommissionRecoveries < ActiveRecord::Migration[8.1]
  def up
    add_reference :funds, :original_fund, foreign_key: { to_table: :funds }
    add_column :funds, :recovery_parts, :jsonb
    remove_check_constraint :funds, name: "commission_credit"
    add_check_constraint :funds, <<~SQL.squish, name: "service_fund_changes"
      balance >= 0 AND frozen_balance >= 0 AND frozen_change = 0 AND (
        (kind IN (1, 6) AND amount > 0 AND balance >= amount AND original_fund_id IS NULL AND recovery_parts IS NULL)
        OR (kind = 5 AND amount < 0 AND original_fund_id IS NULL AND recovery_parts IS NOT NULL
          AND jsonb_typeof(recovery_parts) = 'object' AND recovery_parts <> '{}'::jsonb)
        OR (kind = 7 AND amount > 0 AND balance >= amount AND original_fund_id IS NOT NULL AND original_fund_id < id AND recovery_parts IS NULL))
    SQL
    add_index :funds, [ :user_id, :order_id ], where: "kind = 1", name: "commission_account_orders"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM funds WHERE kind IN (5, 7))
        OR EXISTS (SELECT 1 FROM orders WHERE details ? 'recovery_events' OR details ? 'recovery_approved_cents')")
      raise ActiveRecord::IrreversibleMigration, "请保留已提交的追回依据、扣款及冲正记录"
    end
    remove_index :funds, name: "commission_account_orders"
    remove_check_constraint :funds, name: "service_fund_changes"
    add_check_constraint :funds, "kind IN (1, 6) AND amount > 0 AND frozen_change = 0 AND balance >= amount AND frozen_balance >= 0",
      name: "commission_credit"
    remove_column :funds, :recovery_parts
    remove_reference :funds, :original_fund, foreign_key: { to_table: :funds }
  end
end
