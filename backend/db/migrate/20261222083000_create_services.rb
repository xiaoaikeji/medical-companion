class CreateServices < ActiveRecord::Migration[8.1]
  def up
    create_table :services do |t|
      t.references :category, null: false, foreign_key: true
      t.string :code, null: false, index: { unique: true }
      t.string :name, null: false
      t.string :location_type, null: false, default: "hospital"
      t.integer :duration
      t.bigint :price, null: false
      t.bigint :original_price
      t.boolean :enabled, default: false, null: false
      t.boolean :recommend, default: false, null: false
      t.integer :sort, default: 0, null: false
      t.text :note
      t.jsonb :details, null: false, default: {}
      t.jsonb :rules, null: false, default: {}
      t.datetime :deleted_at
      t.integer :lock_version, default: 0, null: false
      t.timestamps
      t.check_constraint "price > 0 AND original_price > 0 AND duration > 0", name: "positive_service_values"
      t.check_constraint "NOT enabled OR (duration IS NOT NULL AND deleted_at IS NULL)", name: "open_service"
      t.check_constraint "location_type IN ('hospital', 'home') AND length(trim(name)) > 0 AND code ~ '^[a-zA-Z0-9_.-]{1,100}$'", name: "service_identity"
      t.index [ :enabled, :sort, :id ]
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration if select_value("SELECT EXISTS(SELECT 1 FROM services)")
    drop_table :services
  end
end
