class OpenServiceDirectory < ActiveRecord::Migration[8.1]
  def change
    add_column :areas, :sort, :integer, default: 0, null: false
    add_column :areas, :enabled, :boolean, default: false, null: false
    add_column :areas, :note, :text
    add_index :areas, %i[sort id], where: "enabled", name: "open_area_order"

    create_table :hospitals do |t|
      t.references :area, null: false, foreign_key: { on_delete: :restrict }
      t.string :name, limit: 200, null: false
      t.string :address, limit: 500, null: false
      t.decimal :longitude, :latitude, precision: 10, scale: 7
      t.integer :sort, default: 0, null: false
      t.boolean :enabled, default: false, null: false
      t.text :note
      t.datetime :deleted_at
      t.timestamps
    end
    add_index :hospitals, %i[area_id sort id], where: "enabled AND deleted_at IS NULL", name: "visible_hospitals"
    add_index :hospitals, %i[area_id name address], unique: true, where: "deleted_at IS NULL", name: "current_campus"
    add_check_constraint :hospitals, "deleted_at IS NULL OR NOT enabled", name: "archived_hospitals_disabled"
    add_check_constraint :hospitals, "(latitude IS NULL AND longitude IS NULL) OR
      (latitude IS NOT NULL AND longitude IS NOT NULL AND latitude BETWEEN -90 AND 90
      AND longitude BETWEEN -180 AND 180 AND (longitude <> 0 OR latitude <> 0))", name: "hospital_point"
  end
end
