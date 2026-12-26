class CreateReviews < ActiveRecord::Migration[8.1]
  def up
    create_table :reviews do |t|
      t.references :order, null: false, foreign_key: true, index: false
      t.references :taker, null: false, foreign_key: true, index: false
      t.references :worker, null: false, foreign_key: { to_table: :users }, index: false
      t.integer :direction, null: false
      t.integer :version, null: false
      t.integer :rating, null: false
      t.integer :status, null: false
      t.text :content
      t.timestamps
      t.index [ :order_id, :direction ], unique: true
      t.index [ :taker_id, :id ], where: "direction = 1 AND status = 1", name: "public_taker_reviews"
      t.check_constraint "direction IN (1,2) AND rating BETWEEN 1 AND 5 AND status IN (0,1,2,3) AND version > 0", name: "review_terms"
    end
  end

  def down
    execute "LOCK TABLE reviews IN ACCESS EXCLUSIVE MODE"
    if select_value("SELECT EXISTS(SELECT FROM reviews) OR EXISTS(SELECT FROM orders WHERE jsonb_exists(details,'review_controls'))")
      raise ActiveRecord::IrreversibleMigration, "请保留评价及原单历史，不能直接回退"
    end
    drop_table :reviews
  end
end
