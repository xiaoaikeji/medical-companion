class CreateOrders < ActiveRecord::Migration[8.1]
  def up
    # V1.11 table 19, service appointments only. Pass sales, payments and
    # fulfillment are separate integrations and do not create appointments.
    create_table :orders do |t|
      t.string :order_no, null: false, limit: 40, index: { unique: true }
      t.references :user, :app, :patient, :service, :area, null: false, foreign_key: true, index: false
      t.references :hospital, :taker, foreign_key: true
      t.string :idempotency_key, limit: 64, null: false
      t.string :request_digest, limit: 64, null: false
      t.string :status, limit: 30, null: false
      t.string :payment_status, :refund_status, limit: 20, null: false
      t.boolean :priced, null: false
      t.bigint :payable, null: false
      t.bigint :paid, :refunded, null: false, default: 0
      t.datetime :scheduled_at, :paid_at, :completed_at
      t.jsonb :snapshot, :details, null: false, default: {}
      t.integer :lock_version, null: false, default: 0
      t.timestamps

      t.index [ :user_id, :idempotency_key ], unique: true
      %i[user_id app_id patient_id status service_id].each { |column| t.index [ column, :id ] }
      t.index [ :area_id, :scheduled_at ]
      t.check_constraint "btrim(order_no) <> '' AND btrim(idempotency_key) <> ''", name: "order_keys"
      t.check_constraint <<~SQL.squish, name: "order_states"
        status IN ('coordinating','pending_payment','pending_confirmation','scheduled','in_service','pending_completion','completed','cancelled')
        AND payment_status IN ('unpaid','paying','paid','covered','closed')
        AND refund_status IN ('none','processing','partial','full')
        AND (status = 'completed') = (completed_at IS NOT NULL)
        AND (status NOT IN ('pending_confirmation','scheduled','in_service','pending_completion','completed')
             OR payment_status IN ('paid','covered'))
        AND (status <> 'coordinating' OR (NOT priced AND payment_status = 'unpaid'))
        AND (status <> 'pending_payment' OR (priced AND payable > 0 AND payment_status IN ('unpaid','paying')))
        AND (payment_status <> 'closed' OR status = 'cancelled')
      SQL
      t.check_constraint <<~SQL.squish, name: "order_totals"
        refunded >= 0 AND refunded <= paid AND paid <= payable
        AND (priced OR (payable = 0 AND payment_status IN ('unpaid','closed')))
        AND (payment_status <> 'paid' OR (paid > 0 AND paid = payable AND paid_at IS NOT NULL))
        AND (payment_status = 'paid' OR paid = 0)
        AND (payment_status <> 'covered' OR (priced AND payable = 0))
      SQL
      t.check_constraint <<~SQL.squish, name: "order_snapshot"
        (jsonb_typeof(snapshot->'item') = 'object' AND jsonb_typeof(snapshot->'patient') = 'object'
         AND jsonb_typeof(snapshot->'location') = 'object' AND jsonb_typeof(details->'contact') = 'object'
         AND details#>>'{source,platform}' = 'wechat' AND btrim(details#>>'{source,appid}') <> '') IS TRUE
        AND NOT jsonb_path_exists(snapshot, '$.**.id_number') AND NOT jsonb_path_exists(snapshot, '$.**.insurance_number')
        AND NOT jsonb_path_exists(details, '$.**.id_number') AND NOT jsonb_path_exists(details, '$.**.insurance_number')
      SQL
    end
    add_foreign_key :orders, :patients, column: [ :patient_id, :user_id ], primary_key: [ :id, :user_id ]
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "请先保全预约订单和历史快照" if select_value("SELECT EXISTS(SELECT 1 FROM orders)")

    drop_table :orders
  end
end
