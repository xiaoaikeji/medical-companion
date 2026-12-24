class AddAppointmentCheckout < ActiveRecord::Migration[8.1]
  # Existing orders may have only an indicative price. Never backfill a
  # confirmation, a payment deadline or a hold on behalf of those buyers.
  def up
    add_column :orders, :checkout, :jsonb
    add_column :orders, :expires_at, :datetime
    allow_settlement(true)
    add_check_constraint :orders, <<~SQL.squish, name: "appointment_checkout"
      (checkout IS NULL AND expires_at IS NULL AND status <> 'pending_settlement')
      OR (checkout IS NOT NULL AND jsonb_typeof(checkout) = 'object'
        AND checkout ? 'confirmed_at' AND checkout ? 'fingerprint'
        AND priced AND checkout ? 'payable' AND (checkout->>'payable')::bigint = payable
        AND (status <> 'pending_payment' OR expires_at IS NOT NULL)
        AND (status <> 'pending_settlement' OR (payable = 0 AND expires_at IS NULL AND payment_status = 'unpaid')))
    SQL
  end

  def down
    if select_value("SELECT EXISTS(SELECT 1 FROM orders WHERE checkout IS NOT NULL)")
      raise ActiveRecord::IrreversibleMigration, "请先保全预约报价、权益与占位记录"
    end
    remove_check_constraint :orders, name: "appointment_checkout"
    allow_settlement(false)
    remove_column :orders, :expires_at
    remove_column :orders, :checkout
  end

  private

  def allow_settlement(enabled)
    remove_check_constraint :orders, name: "order_states"
    states = %w[coordinating pending_payment pending_confirmation scheduled in_service pending_completion completed cancelled]
    states << "pending_settlement" if enabled
    add_check_constraint :orders, <<~SQL.squish, name: "order_states"
      status IN (#{states.map { |name| connection.quote(name) }.join(",")})
      AND payment_status IN ('unpaid','paying','paid','covered','closed')
      AND refund_status IN ('none','processing','partial','full')
      AND (status = 'completed') = (completed_at IS NOT NULL)
      AND (status NOT IN ('pending_confirmation','scheduled','in_service','pending_completion','completed')
           OR payment_status IN ('paid','covered'))
      AND (status <> 'coordinating' OR (NOT priced AND payment_status = 'unpaid'))
      AND (status <> 'pending_payment' OR (priced AND payable > 0 AND payment_status IN ('unpaid','paying')))
      AND (payment_status <> 'closed' OR status = 'cancelled')
    SQL
  end
end
