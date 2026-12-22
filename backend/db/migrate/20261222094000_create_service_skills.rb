class CreateServiceSkills < ActiveRecord::Migration[8.1]
  def up
    create_table :skills do |t|
      t.string :name, null: false, limit: 100
      t.integer :kind, null: false, limit: 2
      t.jsonb :rules, null: false, default: {}
      t.boolean :enabled, null: false, default: true
      t.integer :sort, null: false, default: 0
      t.text :note
      t.timestamps
      t.index [ :kind, :name ], unique: true
      t.check_constraint "kind IN (1,2) AND length(trim(name)) > 0 AND jsonb_typeof(rules) = 'object'", name: "skill_definition"
    end
    create_table :service_skills do |t|
      t.references :service, null: false, foreign_key: true
      t.references :skill, null: false, foreign_key: true
      t.integer :group_no, null: false
      t.timestamps
      t.index [ :service_id, :group_no, :skill_id ], unique: true
      t.check_constraint "group_no > 0", name: "positive_skill_group"
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration if select_value("SELECT EXISTS(SELECT 1 FROM skills)")
    drop_table :service_skills
    drop_table :skills
  end
end
