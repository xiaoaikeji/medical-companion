class RecordAccountClosures < ActiveRecord::Migration[8.1]
  def up
    constraints(true)
    create_table :account_closures do |t|
      t.references :user, null: false, index: { unique: true }, foreign_key: true
      t.references :user_app, null: false, foreign_key: true
      t.string :number, null: false, limit: 12, index: { unique: true }
      t.jsonb :coupon_ids, null: false, default: []
      t.integer :points, null: false
      t.datetime :created_at, null: false
      t.check_constraint "number ~ '^[0-9]{12}$' AND points >= 0 AND jsonb_typeof(coupon_ids) = 'array'", name: "closure_receipt"
    end

    create_table :account_handovers do |t|
      t.references :user_app, null: false, foreign_key: true
      t.references :from_user, null: false, foreign_key: { to_table: :users }
      t.references :to_user, null: false, foreign_key: { to_table: :users }
      t.string :reason, null: false
      t.string :confirmation_digest, null: false, limit: 64
      t.datetime :created_at, null: false
      t.index [ :from_user_id, :user_app_id ], unique: true
      t.index [ :to_user_id, :user_app_id ], unique: true
      t.index :confirmation_digest, unique: true
      t.check_constraint "from_user_id <> to_user_id AND reason = 'reregistration' AND confirmation_digest ~ '^[0-9a-f]{64}$'",
        name: "distinct_account_owners"
    end
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM account_closures UNION ALL SELECT 1 FROM account_handovers)")
      raise ActiveRecord::IrreversibleMigration, "保留已注销账号及交接凭据"
    end
    constraints(false)
    drop_table :account_handovers
    drop_table :account_closures
  end

  private

  def constraints(enabled)
    replace(:users, "valid_terminal_user", <<~SQL)
      platform IN ('wechat','douyin') AND status IN ('active','disabled'#{", 'cancelled'" if enabled})
      AND user_no ~ '^[1-9][0-9]{7}$'
    SQL
    replace(:coupons, "coupon_period", <<~SQL)
      expires_at > starts_at AND state IN ('available','held','used','expired','replaced'#{", 'closed'" if enabled})
    SQL
    replace(:point_operations, "known_point_event", <<~SQL)
      kind IN ('grant','manual_add','manual_sub','hold','release','spend','return','revoke','expire'#{", 'waive'" if enabled})
    SQL
    replace(:points, "point_direction_and_source", <<~SQL)
      (kind IN ('manual_add','grant') AND points > 0 AND source_id IS NULL) OR
      (kind = 'return' AND points > 0 AND source_id IS NOT NULL) OR
      (kind IN ('expire','manual_sub','revoke','spend'#{", 'waive'" if enabled}) AND
       points < 0 AND source_id IS NOT NULL AND expires_at IS NULL)
    SQL
  end

  def replace(table, name, rule)
    remove_check_constraint table, name: name
    add_check_constraint table, rule, name: name
  end
end
