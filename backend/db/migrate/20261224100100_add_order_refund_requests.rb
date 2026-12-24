class AddOrderRefundRequests < ActiveRecord::Migration[8.1]
  def up
    add_column :orders, :refund, :jsonb, null: false, default: {}
    add_check_constraint :orders, <<~SQL.squish, name: "order_refund_items"
      jsonb_typeof(refund) = 'object' AND
      (NOT refund ? 'items' OR jsonb_typeof(refund->'items') = 'array')
    SQL
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM orders WHERE refund <> '{}'::jsonb)")
      raise ActiveRecord::IrreversibleMigration, "请保留已登记的退款明细，暂停新申请并前向修复"
    end
    remove_column :orders, :refund
  end
end
