class CreateTakers < ActiveRecord::Migration[8.1]
  def up
    create_table :takers do |t|
      t.references :user, foreign_key: true, index: false
      t.references :area, null: false, foreign_key: true, index: false
      t.string :name, :nickname, limit: 100, null: false
      t.string :phone, limit: 30, null: false
      t.integer :gender, limit: 2
      t.jsonb :profile, :audit, null: false, default: {}
      t.datetime :applied_at
      t.boolean :recommend, null: false, default: false
      t.integer :status, limit: 2, null: false, default: 0
      t.integer :sort, null: false, default: 0
      t.text :note
      t.datetime :deleted_at
      t.timestamps

      t.index :user_id, unique: true, where: "user_id IS NOT NULL AND deleted_at IS NULL", name: "live_taker"
      t.index [ :area_id, :status ], name: "taker_area"
      t.check_constraint "status BETWEEN 0 AND 4", name: "taker_status"
      t.check_constraint "jsonb_typeof(profile) = 'object' AND jsonb_typeof(audit) = 'object' AND " \
        "jsonb_typeof(COALESCE(profile->'area_ids', '[]')) = 'array'", name: "taker_profile"
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration if select_value("SELECT EXISTS(SELECT 1 FROM takers)")

    drop_table :takers
  end
end
