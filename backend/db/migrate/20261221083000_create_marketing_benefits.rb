class CreateMarketingBenefits < ActiveRecord::Migration[8.1]
  def up
    create_table :marketing_offers do |t|
      t.string :kind, :name, null: false
      t.boolean :enabled, null: false, default: false
      t.integer :stock, :per_user
      t.integer :lock_version, null: false, default: 0
      t.references :category, foreign_key: true
      t.jsonb :terms, null: false
      t.timestamps
    end
    add_check_constraint :marketing_offers, <<~SQL, name: "valid_offer"
      (kind = 'coupon' AND stock IS NOT NULL AND stock > 0 AND per_user IS NOT NULL AND per_user > 0)
      OR (kind = 'plan' AND (stock IS NULL OR stock >= 0) AND (per_user IS NULL OR per_user > 0))
    SQL
    create_table :coupons do |t|
      ownership(t)
      t.string :source, null: false
      t.string :order_number
      t.datetime :starts_at, :expires_at, null: false
      t.references :replacement_for, foreign_key: { to_table: :coupons }, index: { unique: true }
    end
    add_check_constraint :coupons, "expires_at > starts_at AND state IN ('available','held','used','expired','replaced')", name: "coupon_period"
    create_table :pass_purchases do |t|
      ownership(t)
      t.string :number, null: false, index: { unique: true }
      t.bigint :paid
      t.datetime :paid_at
    end
    create_table :pass_cards do |t|
      t.references :pass_purchase, null: false, index: { unique: true }, foreign_key: true
      t.references :holder, null: false, foreign_key: { to_table: :users }
      t.datetime :activated_at, :activate_by, :expires_at
      t.string :gift_key
      t.datetime :gift_until
      t.timestamps
    end
    create_table :pass_entries do |t|
      t.references :pass_card, :user, null: false, foreign_key: true
      t.string :kind, :state, :number, :bucket, null: false
      t.string :item
      t.integer :units, null: false
      t.bigint :cents, null: false, default: 0
      t.timestamps
    end
    add_index :pass_entries, [ :kind, :number ], unique: true
    add_check_constraint :pass_entries, "units > 0 AND cents >= 0 AND kind IN ('use', 'refund')", name: "positive_pass_entry"
    create_table :marketing_events do |t|
      t.references :user, null: false, foreign_key: true
      t.references :app, :coupon, :pass_purchase, :pass_card, :pass_entry, foreign_key: true
      t.references :actor, foreign_key: { to_table: :admins }
      t.string :kind, :action, :number, null: false
      t.jsonb :facts, :result, null: false, default: {}
      t.timestamps
    end
    add_index :marketing_events, [ :kind, :action, :number ], unique: true
  end

  def down
    if select_value("SELECT EXISTS(SELECT 1 FROM marketing_offers UNION ALL SELECT 1 FROM marketing_events UNION ALL SELECT 1 FROM settings WHERE key IN ('marketing_coupon','marketing_plan'))")
      raise ActiveRecord::IrreversibleMigration, "请保留营销配置和权益历史"
    end
    %i[marketing_events pass_entries pass_cards pass_purchases coupons marketing_offers].each { |name| drop_table name }
  end

  private

  def ownership(t)
    t.references :marketing_offer, :user, null: false, foreign_key: true
    t.references :app, foreign_key: true
    t.jsonb :snapshot, null: false
    t.string :state, null: false
    t.timestamps
  end
end
