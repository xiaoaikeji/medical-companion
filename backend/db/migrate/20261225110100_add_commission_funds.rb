class AddCommissionFunds < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :balance, :bigint, default: 0, null: false
    add_column :users, :frozen_balance, :bigint, default: 0, null: false
    add_check_constraint :users, "balance >= 0 AND frozen_balance >= 0", name: "nonnegative_wallet"
    create_table :funds do |t|
      t.references :user, null: false, foreign_key: true
      t.references :order, null: false, foreign_key: true, index: false
      t.integer :kind, null: false
      t.bigint :amount, null: false
      t.bigint :frozen_change, null: false
      t.bigint :balance, null: false
      t.bigint :frozen_balance, null: false
      t.string :idempotency_key, null: false
      t.datetime :created_at, null: false
      t.index :idempotency_key, unique: true
      t.index :order_id, unique: true, where: "kind = 1", name: "commission_once"
      t.check_constraint "kind = 1 AND amount > 0 AND frozen_change = 0 AND balance >= amount AND frozen_balance >= 0",
        name: "commission_credit"
    end
    add_index :orders, "(details->>'commission_payee_id')", name: "commission_owner", where: "status = 'completed'"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM funds) OR EXISTS (SELECT 1 FROM users WHERE balance <> 0 OR frozen_balance <> 0)
        OR EXISTS (SELECT 1 FROM orders WHERE details#>>'{commission,status}' IN ('paid','settled') OR details ? 'commission_adjustments')")
      raise ActiveRecord::IrreversibleMigration, "已有佣金或余额记录，请先停用任务并保留账务数据"
    end
    remove_index :orders, name: "commission_owner"
    drop_table :funds
    remove_check_constraint :users, name: "nonnegative_wallet"
    remove_column :users, :frozen_balance
    remove_column :users, :balance
  end
end
