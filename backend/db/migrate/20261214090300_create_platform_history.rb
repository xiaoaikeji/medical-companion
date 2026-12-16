class CreatePlatformHistory < ActiveRecord::Migration[8.1]
  def change
    create_table "wechat_notification_events" do |t|
      t.bigint "app_id", null: false
      t.datetime "created_at", null: false
      t.integer "error_code"
      t.string "event_key", null: false
      t.string "kind", null: false
      t.text "message", null: false
      t.string "status", null: false
      t.datetime "updated_at", null: false
      t.index [ "app_id", "event_key" ], name: "index_wechat_notification_events_on_app_id_and_event_key", unique: true
      t.index [ "app_id" ], name: "index_wechat_notification_events_on_app_id"
      t.index [ "status", "id" ], name: "index_wechat_notification_events_on_status_and_id"
    end

    create_table "wechat_plugin_updates" do |t|
      t.bigint "app_id", null: false
      t.boolean "confirmed", default: false, null: false
      t.datetime "created_at", null: false
      t.string "plugin_appid", null: false
      t.datetime "updated_at", null: false
      t.string "version", null: false
      t.index [ "app_id", "plugin_appid" ], name: "index_wechat_plugin_updates_on_app_id_and_plugin_appid", unique: true
      t.index [ "app_id" ], name: "index_wechat_plugin_updates_on_app_id"
    end

    add_foreign_key "wechat_notification_events", "apps"
    add_foreign_key "wechat_plugin_updates", "apps", on_delete: :cascade
  end
end
