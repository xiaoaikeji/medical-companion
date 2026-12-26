class IndexReviewAppeals < ActiveRecord::Migration[8.1]
  def up
    add_index :logs, "(details->>'appeal_no')", name: :unique_review_appeal,
      unique: true, where: "action = 'appointment.review_appealed'"
  end

  def down
    if select_value("SELECT 1 FROM logs WHERE action IN ('appointment.review_appealed','appointment.review_low') LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "请保留申诉和差评跟进记录"
    end
    remove_index :logs, name: :unique_review_appeal
  end
end
