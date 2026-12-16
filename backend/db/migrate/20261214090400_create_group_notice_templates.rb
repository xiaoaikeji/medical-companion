class CreateGroupNoticeTemplates < ActiveRecord::Migration[8.1]
  def change
    create_table "group_notice_templates" do |t|
      t.datetime "created_at", null: false
      t.boolean "enabled", default: false, null: false
      t.string "event", null: false
      t.integer "generation", default: 0, null: false
      t.jsonb "messages", null: false
      t.string "name", null: false
      t.datetime "updated_at", null: false
      t.index [ "event" ], name: "index_group_notice_templates_on_event", unique: true, where: "enabled"
    end
  end
end
