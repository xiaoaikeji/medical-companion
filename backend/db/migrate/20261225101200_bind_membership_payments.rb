class BindMembershipPayments < ActiveRecord::Migration[8.1]
  def up
    add_reference :membership_records, :app, foreign_key: true
    add_column :membership_records, :fee, :jsonb, null: false, default: {}
    add_column :membership_records, :payment_no, :string, limit: 20
    add_column :membership_records, :payment, :jsonb, null: false, default: {}
    add_column :membership_records, :paid, :bigint
    add_column :membership_records, :paid_at, :datetime
    add_column :membership_records, :expires_at, :datetime
    add_column :membership_records, :refund, :jsonb, null: false, default: {}
    add_column :membership_records, :refunded, :bigint, null: false, default: 0
    add_column :membership_records, :refund_status, :string, null: false, default: "none"
    add_index :membership_records, :payment_no, unique: true, where: "payment_no IS NOT NULL"
    add_index :membership_records, "(payment->>'mch_id'), (payment->>'transaction_no')", unique: true,
      where: "payment_no IS NOT NULL", name: "unique_fee_transaction"
    add_check_constraint :membership_records, "refunded >= 0 AND refunded <= COALESCE(paid,0)
      AND (payment_no IS NULL OR (payment_no ~ '^[0-9]{20}$' AND cents > 0 AND app_id IS NOT NULL AND kind = 'purchase'))
      AND (NOT refund ? 'items' OR jsonb_typeof(refund->'items') = 'array')", name: "membership_payment_balance"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM membership_records WHERE app_id IS NOT NULL OR payment_no IS NOT NULL OR fee <> '{}' OR refund <> '{}')")
      raise ActiveRecord::IrreversibleMigration, "请保留会费凭证、资格与未决退款，停用新入口并前向修复"
    end
    remove_reference :membership_records, :app, foreign_key: true
    remove_columns :membership_records, :fee, :payment_no, :payment, :paid, :paid_at, :expires_at, :refund, :refunded, :refund_status
  end
end
