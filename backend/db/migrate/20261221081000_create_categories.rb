class CreateCategories < ActiveRecord::Migration[8.1]
  def up
    create_table :categories do |t|
      t.references :parent, foreign_key: { to_table: :categories }
      t.string :kind, :name, null: false
      t.string :position
      t.text :description
      t.integer :sort_order, :lock_version, null: false, default: 0
      t.string :state, null: false, default: "active"
      t.timestamps
    end
    add_index :categories, [ :kind, :parent_id, :sort_order ]
    add_check_constraint :categories, "(parent_id IS NULL OR parent_id <> id) AND state IN ('active','disabled','archived')", name: "category_state_parent"
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "请保留分类及其历史引用" if select_value("SELECT EXISTS(SELECT 1 FROM categories)")

    drop_table :categories
  end
end
