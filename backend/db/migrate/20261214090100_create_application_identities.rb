class CreateApplicationIdentities < ActiveRecord::Migration[8.1]
  def change
    create_table "apps" do |t|
      t.string "app_type", default: "mini_program", null: false
      t.string "appid", null: false
      t.text "appsecret"
      t.text "callback_encoding_aes_key"
      t.text "callback_token"
      t.datetime "created_at", null: false
      t.integer "lock_version", default: 0, null: false
      t.text "memo"
      t.string "nickname"
      t.bigint "open_platform_account_id"
      t.jsonb "page_presentation", default: {}, null: false
      t.string "provider", null: false
      t.string "status", default: "disabled", null: false
      t.datetime "updated_at", null: false
      t.string "verified_digest"
      t.string "wechat_original_id"
      t.index [ "open_platform_account_id" ], name: "index_apps_on_open_platform_account_id"
      t.index [ "provider", "appid" ], name: "index_apps_on_provider_and_appid", unique: true
      t.index [ "wechat_original_id" ], name: "index_apps_on_wechat_original_id", unique: true, where: "(wechat_original_id IS NOT NULL)"
      t.check_constraint "app_type::text = 'mini_program'::text OR app_type::text = 'official_account'::text AND provider::text = 'wechat'::text", name: "apps_supported_type"
      t.check_constraint "provider::text = ANY (ARRAY['wechat'::character varying, 'douyin'::character varying]::text[])", name: "apps_provider_valid"
      t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'auditing'::character varying, 'disabled'::character varying]::text[])", name: "apps_status_valid"
    end

    create_table "users" do |t|
      t.string "avatar_url", limit: 500
      t.datetime "created_at", null: false
      t.datetime "last_login_at"
      t.jsonb "login_profile", default: {}, null: false
      t.string "mobile", limit: 30
      t.datetime "mobile_verified_at"
      t.string "nickname", limit: 100
      t.string "platform", null: false
      t.string "status", default: "active", null: false
      t.datetime "updated_at", null: false
      t.string "user_no", limit: 8, null: false
      t.integer "session_version", default: 0, null: false
      t.index [ "id" ], name: "users_pending_ip_location", where: "((login_profile ? 'first_ip'::text) AND (NOT (login_profile ? 'region'::text)))"
      t.index [ "user_no" ], name: "index_users_on_user_no", unique: true
      t.check_constraint "(platform::text = ANY (ARRAY['wechat'::character varying, 'douyin'::character varying]::text[])) AND (status::text = ANY (ARRAY['active'::character varying, 'disabled'::character varying]::text[])) AND user_no::text ~ '^[1-9][0-9]{7}$'::text", name: "valid_terminal_user"
      t.check_constraint "jsonb_typeof(login_profile) = 'object'::text", name: "user_login_profile_object"
    end

    create_table "user_apps" do |t|
      t.string "appid", limit: 100, null: false
      t.datetime "created_at", null: false
      t.jsonb "first_entry", default: {}, null: false
      t.datetime "last_sign_in_at"
      t.string "openid", limit: 150, null: false
      t.string "provider", null: false
      t.jsonb "sessions", default: {}, null: false
      t.integer "sign_in_count", default: 0, null: false
      t.string "status", default: "active", null: false
      t.string "unionid", limit: 150
      t.datetime "updated_at", null: false
      t.bigint "user_id", null: false
      t.index [ "provider", "appid", "openid" ], name: "index_user_apps_on_provider_and_appid_and_openid", unique: true
      t.index [ "provider", "unionid" ], name: "index_user_apps_on_provider_and_unionid"
      t.index [ "user_id", "provider", "appid" ], name: "index_user_apps_on_user_id_and_provider_and_appid", unique: true
      t.index [ "user_id" ], name: "index_user_apps_on_user_id"
      t.check_constraint "(status::text = ANY (ARRAY['active'::character varying, 'disabled'::character varying]::text[])) AND sign_in_count >= 0", name: "valid_user_app"
      t.check_constraint "jsonb_typeof(first_entry) = 'object'::text", name: "user_app_first_entry_object"
      t.check_constraint "jsonb_typeof(sessions) = 'object'::text", name: "user_app_sessions_object"
    end

    create_table "open_platform_accounts" do |t|
      t.datetime "created_at", null: false
      t.bigint "created_via_app_id", null: false
      t.string "name", limit: 120, null: false
      t.string "open_appid", limit: 60, null: false
      t.bigint "operator_id", null: false
      t.datetime "updated_at", null: false
      t.index [ "created_via_app_id" ], name: "index_open_platform_accounts_on_created_via_app_id"
      t.index [ "open_appid" ], name: "index_open_platform_accounts_on_open_appid", unique: true
      t.index [ "operator_id" ], name: "index_open_platform_accounts_on_operator_id"
    end

    create_table "app_authorizations" do |t|
      t.bigint "app_id", null: false
      t.datetime "authorized_at"
      t.datetime "created_at", null: false
      t.datetime "event_at"
      t.bigint "initiator_id"
      t.string "original_id"
      t.text "refresh_token"
      t.datetime "revoked_at"
      t.jsonb "scopes", default: [], null: false
      t.string "state_digest"
      t.datetime "state_expires_at"
      t.datetime "updated_at", null: false
      t.index [ "app_id" ], name: "index_app_authorizations_on_app_id", unique: true
      t.index [ "initiator_id" ], name: "index_app_authorizations_on_initiator_id"
    end

    add_foreign_key "app_authorizations", "admins", column: "initiator_id"
    add_foreign_key "app_authorizations", "apps"
    add_foreign_key "apps", "open_platform_accounts"
    add_foreign_key "open_platform_accounts", "admins", column: "operator_id"
    add_foreign_key "open_platform_accounts", "apps", column: "created_via_app_id"
    add_foreign_key "user_apps", "apps", column: [ "provider", "appid" ], primary_key: [ "provider", "appid" ]
    add_foreign_key "user_apps", "users"
  end
end
