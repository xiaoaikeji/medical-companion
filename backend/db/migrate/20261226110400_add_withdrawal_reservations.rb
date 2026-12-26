class AddWithdrawalReservations < ActiveRecord::Migration[8.1]
  SERVICE = <<~SQL.squish.freeze
    balance >= 0 AND frozen_balance >= 0 AND frozen_change = 0 AND (
      (kind IN (1, 6) AND amount > 0 AND balance >= amount AND original_fund_id IS NULL AND recovery_parts IS NULL)
      OR (kind = 5 AND amount < 0 AND original_fund_id IS NULL AND recovery_parts IS NOT NULL
        AND jsonb_typeof(recovery_parts) = 'object' AND recovery_parts <> '{}'::jsonb)
      OR (kind = 7 AND amount > 0 AND balance >= amount AND original_fund_id IS NOT NULL AND original_fund_id < id AND recovery_parts IS NULL))
  SQL

  def up
    create_table :withdrawals do |t|
      t.references :user, null: false, foreign_key: true
      t.references :app, null: false, foreign_key: true
      t.string :withdrawal_no, null: false, limit: 20
      t.string :request_key, null: false, limit: 64
      t.bigint :amount, null: false
      t.bigint :fee, null: false
      t.integer :status, null: false, default: 0
      t.jsonb :details, null: false
      t.timestamps
      t.index :withdrawal_no, unique: true
      t.index [ :user_id, :request_key ], unique: true
      t.index [ :user_id, :created_at ]
      t.index [ :id, :user_id ], unique: true
      t.check_constraint "amount > fee AND fee >= 0 AND withdrawal_no ~ '^[0-9]{20}$'", name: "withdrawal_terms"
      t.check_constraint <<~SQL.squish, name: "withdrawal_snapshot"
        (jsonb_typeof(details->'rules') = 'object' AND length(details#>>'{account,encrypted_ref}') > 0
         AND length(details#>>'{account,channel}') > 0 AND
         ((status = 0 AND NOT details ? 'withdrawn_at') OR (status = 6 AND length(details->>'withdrawn_at') > 0))) IS TRUE
      SQL
    end
    add_column :funds, :withdrawal_id, :bigint
    add_foreign_key :funds, :withdrawals, column: [ :withdrawal_id, :user_id ], primary_key: [ :id, :user_id ]
    add_index :funds, [ :withdrawal_id, :kind ], unique: true, where: "withdrawal_id IS NOT NULL"
    change_column_null :funds, :order_id, true
    remove_check_constraint :funds, name: "service_fund_changes"
    add_check_constraint :funds, <<~SQL.squish, name: "wallet_changes"
      (order_id IS NOT NULL AND withdrawal_id IS NULL AND (#{SERVICE})) OR
      (order_id IS NULL AND withdrawal_id IS NOT NULL AND original_fund_id IS NULL AND recovery_parts IS NULL
       AND balance >= 0 AND frozen_balance >= 0 AND frozen_change = -amount AND
       ((kind = 2 AND amount < 0 AND frozen_balance >= frozen_change) OR (kind = 3 AND amount > 0 AND balance >= amount)))
    SQL
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM withdrawals) OR EXISTS (SELECT 1 FROM funds WHERE withdrawal_id IS NOT NULL)
        OR EXISTS (SELECT 1 FROM users WHERE frozen_balance <> 0)")
      raise ActiveRecord::IrreversibleMigration, "请保留提现申请、冻结款与退回凭证"
    end
    remove_check_constraint :funds, name: "wallet_changes"
    add_check_constraint :funds, SERVICE, name: "service_fund_changes"
    change_column_null :funds, :order_id, false
    remove_foreign_key :funds, :withdrawals
    remove_column :funds, :withdrawal_id
    drop_table :withdrawals
  end
end
