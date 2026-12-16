class CreateOperations < ActiveRecord::Migration[8.1]
  def change
    create_table "links" do |t|
      t.bigint "app_id"
      t.datetime "created_at", null: false
      t.string "link_type", default: "none", null: false
      t.string "name", null: false
      t.jsonb "params", default: {}, null: false
      t.string "position", null: false
      t.integer "sort_order", default: 0, null: false
      t.string "status", default: "active", null: false
      t.datetime "updated_at", null: false
      t.text "url"
      t.index [ "app_id", "position", "status", "sort_order", "id" ], name: "index_links_on_app_position_status_and_order"
      t.check_constraint "jsonb_typeof(params) = 'object'::text", name: "links_params_object"
      t.check_constraint "(link_type::text = ANY (ARRAY['none'::character varying, 'page'::character varying, 'tab'::character varying, 'webview'::character varying, 'miniprogram'::character varying, 'contact'::character varying]::text[]))", name: "links_type_valid"
      t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'disabled'::character varying]::text[])", name: "links_status_valid"
    end

    create_table "posters" do |t|
      t.bigint "app_id"
      t.datetime "created_at", null: false
      t.integer "image_height", null: false
      t.integer "image_width", null: false
      t.string "name", null: false
      t.bigint "official_account_qrcode_id"
      t.string "page_path"
      t.string "page_query"
      t.integer "qr_size", null: false
      t.integer "qr_x", null: false
      t.integer "qr_y", null: false
      t.string "target_kind"
      t.datetime "updated_at", null: false
      t.index [ "app_id" ], name: "index_posters_on_app_id"
      t.index [ "official_account_qrcode_id" ], name: "index_posters_on_official_account_qrcode_id"
    end

    create_table "notifications" do |t|
      t.integer "attempt_count", default: 0, null: false
      t.datetime "created_at", null: false
      t.text "error_message"
      t.string "event", limit: 100, null: false
      t.string "idempotency_key", limit: 150
      t.string "job_id", limit: 100
      t.datetime "last_attempt_at", precision: nil
      t.jsonb "payload", default: {}, null: false
      t.jsonb "response_data", default: {}, null: false
      t.datetime "scheduled_at", precision: nil
      t.datetime "sent_at", precision: nil
      t.string "status", limit: 20, null: false
      t.bigint "subject_id", null: false
      t.string "subject_type", limit: 50, null: false
      t.datetime "updated_at", null: false
      t.index [ "event" ], name: "index_notifications_on_event"
      t.index [ "idempotency_key" ], name: "index_notifications_on_idempotency_key", unique: true
      t.index [ "status", "scheduled_at" ], name: "index_notifications_on_status_and_scheduled_at"
      t.index [ "subject_type", "subject_id" ], name: "index_notifications_on_subject_type_and_subject_id"
      t.check_constraint "attempt_count >= 0", name: "notifications_attempts_valid"
      t.check_constraint "jsonb_typeof(payload) = 'object'::text AND jsonb_typeof(response_data) = 'object'::text", name: "notifications_objects_required"
      t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text])", name: "notifications_status_valid"
    end

    create_table "official_account_callbacks" do |t|
      t.bigint "app_id", null: false
      t.datetime "created_at", null: false
      t.string "digest", null: false
      t.text "message", null: false
      t.datetime "processed_at", precision: nil
      t.text "reply_xml"
      t.string "sender_digest", null: false
      t.datetime "updated_at", null: false
      t.index [ "app_id", "digest" ], name: "index_official_account_callbacks_on_app_id_and_digest", unique: true
      t.index [ "app_id", "sender_digest" ], name: "index_official_account_callbacks_on_app_id_and_sender_digest"
      t.index [ "app_id" ], name: "index_official_account_callbacks_on_app_id"
    end

    create_table "official_account_fan_events" do |t|
      t.bigint "app_id", null: false
      t.string "digest", null: false
      t.string "event", null: false
      t.datetime "occurred_at", null: false
      t.text "openid", null: false
      t.string "qr_scene"
      t.index [ "app_id", "digest" ], name: "index_official_account_fan_events_on_app_id_and_digest", unique: true
      t.index [ "app_id" ], name: "index_official_account_fan_events_on_app_id"
    end

    create_table "official_account_fan_syncs" do |t|
      t.bigint "app_id", null: false
      t.datetime "created_at", null: false
      t.string "error"
      t.integer "fan_count"
      t.bigint "operator_id", null: false
      t.string "state", default: "queued", null: false
      t.datetime "updated_at", null: false
      t.index [ "app_id" ], name: "index_official_account_fan_syncs_on_app_id"
      t.index [ "app_id" ], name: "one_active_fan_sync", unique: true, where: "((state)::text = ANY ((ARRAY['queued'::character varying, 'running'::character varying])::text[]))"
      t.index [ "operator_id" ], name: "index_official_account_fan_syncs_on_operator_id"
    end

    create_table "official_account_fans" do |t|
      t.datetime "created_at", null: false
      t.datetime "event_at"
      t.datetime "observed_at", null: false
      t.string "qr_scene"
      t.string "scene"
      t.boolean "subscribed", null: false
      t.datetime "subscribed_at"
      t.datetime "unsubscribed_at"
      t.datetime "updated_at", null: false
      t.bigint "user_app_id", null: false
      t.index [ "user_app_id" ], name: "index_official_account_fans_on_user_app_id", unique: true
    end

    create_table "official_account_menus" do |t|
      t.bigint "app_id", null: false
      t.jsonb "buttons", default: [], null: false
      t.datetime "created_at", null: false
      t.jsonb "observed_buttons"
      t.jsonb "pending_buttons"
      t.integer "revision", default: 0, null: false
      t.datetime "updated_at", null: false
      t.index [ "app_id" ], name: "index_official_account_menus_on_app_id", unique: true
    end

    create_table "official_account_qrcodes" do |t|
      t.bigint "app_id", null: false
      t.datetime "created_at", null: false
      t.string "name", limit: 60, null: false
      t.string "scene", limit: 64, null: false
      t.text "ticket", null: false
      t.datetime "updated_at", null: false
      t.text "url", null: false
      t.index [ "app_id", "scene" ], name: "index_official_account_qrcodes_on_app_id_and_scene", unique: true
      t.index [ "app_id" ], name: "index_official_account_qrcodes_on_app_id"
    end

    add_foreign_key "links", "apps", on_delete: :restrict
    add_foreign_key "official_account_callbacks", "apps"
    add_foreign_key "official_account_fan_events", "apps"
    add_foreign_key "official_account_fan_syncs", "admins", column: "operator_id"
    add_foreign_key "official_account_fan_syncs", "apps"
    add_foreign_key "official_account_fans", "user_apps"
    add_foreign_key "official_account_menus", "apps"
    add_foreign_key "official_account_qrcodes", "apps"
    add_foreign_key "posters", "apps"
    add_foreign_key "posters", "official_account_qrcodes"
  end
end
