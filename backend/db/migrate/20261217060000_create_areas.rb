class CreateAreas < ActiveRecord::Migration[8.1]
  def change
    create_table :areas do |t|
      t.references :parent, foreign_key: { to_table: :areas, on_delete: :restrict }
      t.bigint :src_id, null: false
      t.string :src, null: false
      t.string :version
      t.string :name, :fullname, null: false
      t.string :pinyin, :cidx
      t.decimal :latitude, :longitude, precision: 18, scale: 10
      t.boolean :is_hot, null: false, default: false
      t.datetime :last_active_at
      t.string :zip_code, limit: 60
      t.timestamps
    end
    add_index :areas, %i[src src_id], unique: true
    add_check_constraint :areas, "parent_id IS NULL OR id <> parent_id", name: "areas_not_own_parent"
    add_check_constraint :areas, "(latitude IS NULL AND longitude IS NULL) OR
      (latitude IS NOT NULL AND longitude IS NOT NULL AND latitude BETWEEN -90 AND 90
      AND longitude BETWEEN -180 AND 180)", name: "areas_point"
  end
end
