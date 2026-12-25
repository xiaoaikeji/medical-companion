class BindPassTransactions < ActiveRecord::Migration[8.1]
  def up
    add_column :pass_purchases, :payment_no, :string
    add_column :pass_purchases, :payment, :jsonb, null: false, default: {}
    add_column :pass_purchases, :refund, :jsonb, null: false, default: {}
    add_column :pass_purchases, :refunded, :bigint, null: false, default: 0
    add_column :pass_purchases, :refund_status, :string, null: false, default: "none"
    add_column :pass_purchases, :lock_version, :integer, null: false, default: 0
    add_index :pass_purchases, :payment_no, unique: true
    add_index :pass_purchases, "(payment->>'mch_id'), (payment->>'transaction_no')", unique: true,
      name: "unique_pass_transaction"
    add_check_constraint :pass_purchases, "refunded >= 0 AND refunded <= COALESCE(paid,0) AND
      (NOT refund ? 'items' OR jsonb_typeof(refund->'items') = 'array')", name: "pass_transaction_balance"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM pass_purchases WHERE payment_no IS NOT NULL OR payment <> '{}' OR refund <> '{}')")
      raise ActiveRecord::IrreversibleMigration, "请保留原购卡支付、退款申请和未决锁，暂停新申请并前向修复"
    end
    remove_columns :pass_purchases, :payment_no, :payment, :refund, :refunded, :refund_status, :lock_version
  end
end
