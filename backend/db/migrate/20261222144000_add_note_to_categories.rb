class AddNoteToCategories < ActiveRecord::Migration[8.1]
  def up
    add_column :categories, :note, :text
  end

  def down
    if select_value("SELECT 1 FROM categories WHERE note IS NOT NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "请先保留分类内部备注"
    end

    remove_column :categories, :note
  end
end
