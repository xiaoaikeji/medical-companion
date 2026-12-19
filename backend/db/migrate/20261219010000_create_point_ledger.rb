class CreatePointLedger < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :points, :integer, default: 0, null: false
    create_table :point_operations do |t|
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.references :actor, foreign_key: { to_table: :admins, on_delete: :restrict }
      t.bigint :reference_id
      t.string :number, :source, :kind, :platform, limit: 100, null: false
      t.string :appid
      t.bigint :order_id
      t.string :operation_key, limit: 100, null: false
      t.string :fingerprint, limit: 64, null: false
      t.integer :amount, null: false
      t.datetime :deadline, :paid_at
      t.text :remark, null: false
      t.jsonb :allocation, :discarded, :extensions, default: {}, null: false
      t.datetime :created_at, null: false
      t.index :operation_key, unique: true
      t.index [ :kind, :source, :number ], unique: true
      t.index [ :user_id, :id ], unique: true
      t.index :reference_id, unique: true, where: "kind IN ('release','spend')", name: "one_point_hold_outcome"
      t.index :reference_id, unique: true, where: "kind IN ('manual_add','manual_sub')", name: "one_point_correction"
      t.check_constraint "amount > 0 AND btrim(remark) <> ''", name: "positive_point_request"
      t.check_constraint "kind IN ('grant','manual_add','manual_sub','hold','release','spend','return','revoke','expire')",
        name: "known_point_event"
    end

    create_table :points do |t|
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.references :point_operation, null: false
      t.bigint :source_id, :order_id
      t.string :kind, null: false, limit: 30
      t.integer :points, :balance, null: false
      t.datetime :expires_at
      t.string :idempotency_key, null: false, limit: 100
      t.text :remark, null: false
      t.datetime :created_at, null: false
      t.index :idempotency_key, unique: true
      t.index [ :user_id, :id ], unique: true
      t.index [ :expires_at, :user_id ], where: "expires_at IS NOT NULL"
      t.index [ :point_operation_id, :source_id ], unique: true
      t.index :source_id
      t.check_constraint <<~SQL, name: "point_direction_and_source"
        (kind IN ('manual_add','grant') AND points > 0 AND source_id IS NULL) OR
        (kind = 'return' AND points > 0 AND source_id IS NOT NULL) OR
        (kind IN ('expire','manual_sub','revoke','spend') AND points < 0 AND source_id IS NOT NULL AND expires_at IS NULL)
      SQL
      t.check_constraint "balance >= 0 OR kind IN ('revoke','grant','manual_add','return')", name: "point_debt_limit"
    end

    [ [ :point_operations, :point_operations, :reference_id ], [ :points, :point_operations, :point_operation_id ],
      [ :points, :points, :source_id ] ].each do |table, parent, column|
      add_foreign_key table, parent, column: [ :user_id, column ], primary_key: [ :user_id, :id ], on_delete: :restrict
    end
  end

  def down
    if select_value("SELECT 1 FROM point_operations LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "已有积分记录，请保留账表并停用模块"
    end

    drop_table :points
    drop_table :point_operations
    remove_column :users, :points
  end
end
