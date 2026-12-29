class CreateFavorites < ActiveRecord::Migration[8.1]
  def up
    create_table :favorites do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.references :service, foreign_key: true, index: false
      t.references :taker, foreign_key: true, index: false
      t.timestamps
      t.check_constraint "num_nonnulls(service_id, taker_id) = 1", name: "favorite_one_target"
      t.index [ :user_id, :service_id ], unique: true, where: "service_id IS NOT NULL"
      t.index [ :user_id, :taker_id ], unique: true, where: "taker_id IS NOT NULL"
    end
  end

  def down
    execute "LOCK TABLE favorites IN ACCESS EXCLUSIVE MODE"
    if select_value("SELECT EXISTS(SELECT FROM favorites)")
      raise ActiveRecord::IrreversibleMigration, "已有收藏，请保留数据"
    end
    drop_table :favorites
  end
end
