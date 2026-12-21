class CreateMembershipHistory < ActiveRecord::Migration[8.1]
  def up
    create_table :membership_records do |t|
      t.references :user, null: false, foreign_key: true
      t.references :parent, foreign_key: { to_table: :membership_records }
      t.string :number, null: false, limit: 100, index: { unique: true }
      t.string :kind, null: false
      t.string :state, null: false
      t.bigint :cents, null: false, default: 0
      t.jsonb :data, null: false, default: {}
      t.timestamps
    end
    add_index :membership_records, [ :user_id, :kind, :state ]
    add_check_constraint :membership_records, "cents >= 0 AND jsonb_typeof(data) = 'object'", name: "membership_amount"
    add_check_constraint :membership_records, "(kind = 'refund') = (parent_id IS NOT NULL)", name: "membership_parent"

    create_table :membership_events do |t|
      t.references :user, null: false, foreign_key: true
      t.references :actor, foreign_key: { to_table: :admins }
      t.string :event_key, null: false, index: { unique: true }
      t.string :action, null: false
      t.string :number
      t.integer :version, null: false
      t.jsonb :details, null: false, default: {}
      t.jsonb :qualification
      t.datetime :created_at, null: false
    end
    add_index :membership_events, [ :user_id, :id ], where: "qualification IS NOT NULL", name: "membership_current"
  end

  def down
    if select_value("SELECT EXISTS(SELECT 1 FROM membership_events UNION ALL SELECT 1 FROM membership_records UNION ALL SELECT 1 FROM settings WHERE key = 'membership')")
      raise ActiveRecord::IrreversibleMigration, "保留会员历史，请停写并撤下策略"
    end
    drop_table :membership_events
    drop_table :membership_records
  end
end
