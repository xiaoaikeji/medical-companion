class AddAppointmentPayments < ActiveRecord::Migration[8.1]
  def up
    add_column :orders, :payment_no, :string, limit: 20
    add_column :orders, :payment, :jsonb, default: {}, null: false
    add_index :orders, :payment_no, unique: true, where: "payment_no IS NOT NULL"
    add_index :orders, "(payment->>'channel'), (payment->>'mch_id'), (payment->>'transaction_no')",
      where: "payment->>'transaction_no' IS NOT NULL", unique: true, name: "unique_appointment_transaction"
    add_index :orders, [ :expires_at, :id ], where: "status = 'pending_payment'", name: "appointment_payment_due"
    add_check_constraint :orders, <<~SQL.squish, name: "appointment_payment_identity"
      jsonb_typeof(payment) = 'object' AND
      ((payment_no IS NULL AND payment->>'transaction_no' IS NULL AND NOT payment ? 'config_ref')
      OR (payment_no IS NOT NULL AND payment_no ~ '^[0-9]{20}$'
        AND checkout IS NOT NULL AND expires_at IS NOT NULL AND payable > 0
        AND (payment->>'channel' = 'wechat' AND payment->>'version' IN ('v2', 'v3')
          AND payment->>'mch_id' ~ '^[0-9]{1,32}$' AND payment->>'config_ref' ~ '^[0-9a-f]{64}$'
          AND length(payment->>'appid') > 0 AND length(payment->>'payer_id') > 0) IS TRUE
        AND (payment->>'transaction_no' IS NULL OR payment->>'transaction_no' ~ '^[0-9]{1,64}$')
        AND (payment_status <> 'paid' OR payment->>'transaction_no' IS NOT NULL)))
    SQL
  end

  def down
    if select_value("SELECT EXISTS(SELECT 1 FROM orders WHERE payment_no IS NOT NULL OR payment <> '{}'::jsonb)")
      raise ActiveRecord::IrreversibleMigration, "请先保全原交易、核账和权益结清记录"
    end
    remove_check_constraint :orders, name: "appointment_payment_identity"
    remove_index :orders, name: "appointment_payment_due"
    remove_index :orders, name: "unique_appointment_transaction"
    remove_index :orders, :payment_no
    remove_column :orders, :payment
    remove_column :orders, :payment_no
  end
end
