class CreateTakerSkills < ActiveRecord::Migration[8.1]
  def up
    create_table :taker_skills do |t|
      t.references :taker, null: false, foreign_key: true, index: false
      t.references :skill, null: false, foreign_key: true, index: false
      t.integer :status, limit: 2, null: false, default: 0
      t.jsonb :details, null: false, default: {}
      t.datetime :expires_at
      t.timestamps

      t.index [ :taker_id, :skill_id ], unique: true
      t.index [ :skill_id, :status, :taker_id ], name: "taker_qualification"
      t.index :expires_at, where: "status = 1 AND expires_at IS NOT NULL", name: "skill_expiry"
      t.check_constraint "status BETWEEN 0 AND 3", name: "taker_skill_status"
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration if select_value("SELECT EXISTS(SELECT 1 FROM taker_skills)")

    drop_table :taker_skills
  end
end
