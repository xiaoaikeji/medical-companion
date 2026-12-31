# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_31_121500) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "account_closures", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "user_app_id", null: false
    t.string "number", limit: 12, null: false
    t.jsonb "coupon_ids", default: [], null: false
    t.integer "points", null: false
    t.datetime "created_at", null: false
    t.index ["number"], name: "index_account_closures_on_number", unique: true
    t.index ["user_app_id"], name: "index_account_closures_on_user_app_id"
    t.index ["user_id"], name: "index_account_closures_on_user_id", unique: true
    t.check_constraint "number::text ~ '^[0-9]{12}$'::text AND points >= 0 AND jsonb_typeof(coupon_ids) = 'array'::text", name: "closure_receipt"
  end

  create_table "account_handovers", force: :cascade do |t|
    t.bigint "user_app_id", null: false
    t.bigint "from_user_id", null: false
    t.bigint "to_user_id", null: false
    t.string "reason", null: false
    t.string "confirmation_digest", limit: 64, null: false
    t.datetime "created_at", null: false
    t.index ["confirmation_digest"], name: "index_account_handovers_on_confirmation_digest", unique: true
    t.index ["from_user_id", "user_app_id"], name: "index_account_handovers_on_from_user_id_and_user_app_id", unique: true
    t.index ["from_user_id"], name: "index_account_handovers_on_from_user_id"
    t.index ["to_user_id", "user_app_id"], name: "index_account_handovers_on_to_user_id_and_user_app_id", unique: true
    t.index ["to_user_id"], name: "index_account_handovers_on_to_user_id"
    t.index ["user_app_id"], name: "index_account_handovers_on_user_app_id"
    t.check_constraint "from_user_id <> to_user_id AND reason::text = 'reregistration'::text AND confirmation_digest::text ~ '^[0-9a-f]{64}$'::text", name: "distinct_account_owners"
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.timestamp "created_at", precision: 6, null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.timestamp "created_at", precision: 6, null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "admins", force: :cascade do |t|
    t.jsonb "appearance_overrides", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "current_sign_in_at"
    t.inet "current_sign_in_ip"
    t.boolean "enabled", default: true, null: false
    t.string "encrypted_password", default: "", null: false
    t.datetime "last_sign_in_at"
    t.inet "last_sign_in_ip"
    t.string "name", limit: 100
    t.datetime "remember_created_at"
    t.string "role", limit: 30, default: "operator", null: false
    t.integer "sign_in_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.string "username", limit: 100, null: false
    t.integer "session_version", default: 0, null: false
    t.index ["username"], name: "index_admins_on_username", unique: true
    t.check_constraint "jsonb_typeof(appearance_overrides) = 'object'::text", name: "admin_appearance_object_required"
    t.check_constraint "role::text = ANY (ARRAY['super_admin'::character varying::text, 'operator'::character varying::text, 'customer_service'::character varying::text])", name: "admins_role_allowed"
  end

  create_table "app_authorizations", force: :cascade do |t|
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
    t.index ["app_id"], name: "index_app_authorizations_on_app_id", unique: true
    t.index ["initiator_id"], name: "index_app_authorizations_on_initiator_id"
  end

  create_table "apps", force: :cascade do |t|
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
    t.bigint "staff_epoch", default: 0, null: false
    t.index ["open_platform_account_id"], name: "index_apps_on_open_platform_account_id"
    t.index ["provider", "appid"], name: "index_apps_on_provider_and_appid", unique: true
    t.index ["wechat_original_id"], name: "index_apps_on_wechat_original_id", unique: true, where: "(wechat_original_id IS NOT NULL)"
    t.check_constraint "app_type::text = 'mini_program'::text OR app_type::text = 'official_account'::text AND provider::text = 'wechat'::text", name: "apps_supported_type"
    t.check_constraint "provider::text = ANY (ARRAY['wechat'::character varying::text, 'douyin'::character varying::text])", name: "apps_provider_valid"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'auditing'::character varying::text, 'disabled'::character varying::text])", name: "apps_status_valid"
  end

  create_table "areas", force: :cascade do |t|
    t.bigint "parent_id"
    t.bigint "src_id", null: false
    t.string "src", null: false
    t.string "version"
    t.string "name", null: false
    t.string "fullname", null: false
    t.string "pinyin"
    t.string "cidx"
    t.decimal "latitude", precision: 18, scale: 10
    t.decimal "longitude", precision: 18, scale: 10
    t.boolean "is_hot", default: false, null: false
    t.datetime "last_active_at"
    t.string "zip_code", limit: 60
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "sort", default: 0, null: false
    t.boolean "enabled", default: false, null: false
    t.text "note"
    t.index ["parent_id"], name: "index_areas_on_parent_id"
    t.index ["sort", "id"], name: "open_area_order", where: "enabled"
    t.index ["src", "src_id"], name: "index_areas_on_src_and_src_id", unique: true
    t.check_constraint "latitude IS NULL AND longitude IS NULL OR latitude IS NOT NULL AND longitude IS NOT NULL AND latitude >= '-90'::integer::numeric AND latitude <= 90::numeric AND longitude >= '-180'::integer::numeric AND longitude <= 180::numeric", name: "areas_point"
    t.check_constraint "parent_id IS NULL OR id <> parent_id", name: "areas_not_own_parent"
  end

  create_table "categories", force: :cascade do |t|
    t.bigint "parent_id"
    t.string "kind", null: false
    t.string "name", null: false
    t.string "position"
    t.text "description"
    t.integer "sort_order", default: 0, null: false
    t.integer "lock_version", default: 0, null: false
    t.string "state", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "note"
    t.index ["kind", "parent_id", "sort_order"], name: "index_categories_on_kind_and_parent_id_and_sort_order"
    t.index ["parent_id"], name: "index_categories_on_parent_id"
    t.check_constraint "(parent_id IS NULL OR parent_id <> id) AND (state::text = ANY (ARRAY['active'::character varying, 'disabled'::character varying, 'archived'::character varying]::text[]))", name: "category_state_parent"
  end

  create_table "coupons", force: :cascade do |t|
    t.bigint "marketing_offer_id", null: false
    t.bigint "user_id", null: false
    t.bigint "app_id"
    t.jsonb "snapshot", null: false
    t.string "state", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source", null: false
    t.string "order_number"
    t.datetime "starts_at", null: false
    t.datetime "expires_at", null: false
    t.bigint "replacement_for_id"
    t.index ["app_id"], name: "index_coupons_on_app_id"
    t.index ["marketing_offer_id"], name: "index_coupons_on_marketing_offer_id"
    t.index ["replacement_for_id"], name: "index_coupons_on_replacement_for_id", unique: true
    t.index ["user_id"], name: "index_coupons_on_user_id"
    t.check_constraint "expires_at > starts_at AND (state::text = ANY (ARRAY['available'::character varying, 'held'::character varying, 'used'::character varying, 'expired'::character varying, 'replaced'::character varying, 'closed'::character varying]::text[]))", name: "coupon_period"
  end

  create_table "favorites", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "service_id"
    t.bigint "taker_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "service_id"], name: "index_favorites_on_user_id_and_service_id", unique: true, where: "(service_id IS NOT NULL)"
    t.index ["user_id", "taker_id"], name: "index_favorites_on_user_id_and_taker_id", unique: true, where: "(taker_id IS NOT NULL)"
    t.check_constraint "num_nonnulls(service_id, taker_id) = 1", name: "favorite_one_target"
  end

  create_table "funds", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "order_id"
    t.integer "kind", null: false
    t.bigint "amount", null: false
    t.bigint "frozen_change", null: false
    t.bigint "balance", null: false
    t.bigint "frozen_balance", null: false
    t.string "idempotency_key", null: false
    t.datetime "created_at", null: false
    t.bigint "original_fund_id"
    t.jsonb "recovery_parts"
    t.bigint "withdrawal_id"
    t.index ["idempotency_key"], name: "index_funds_on_idempotency_key", unique: true
    t.index ["order_id", "user_id"], name: "compensation_once", unique: true, where: "(kind = 6)"
    t.index ["order_id"], name: "commission_once", unique: true, where: "(kind = 1)"
    t.index ["original_fund_id"], name: "index_funds_on_original_fund_id"
    t.index ["user_id", "order_id"], name: "commission_account_orders", where: "(kind = 1)"
    t.index ["user_id"], name: "index_funds_on_user_id"
    t.index ["withdrawal_id", "kind"], name: "index_funds_on_withdrawal_id_and_kind", unique: true, where: "(withdrawal_id IS NOT NULL)"
    t.index ["withdrawal_id"], name: "one_withdrawal_outcome", unique: true, where: "(kind = ANY (ARRAY[3, 4]))"
    t.check_constraint "order_id IS NOT NULL AND withdrawal_id IS NULL AND balance >= 0 AND frozen_balance >= 0 AND frozen_change = 0 AND ((kind = ANY (ARRAY[1, 6])) AND amount > 0 AND balance >= amount AND original_fund_id IS NULL AND recovery_parts IS NULL OR kind = 5 AND amount < 0 AND original_fund_id IS NULL AND recovery_parts IS NOT NULL AND jsonb_typeof(recovery_parts) = 'object'::text AND recovery_parts <> '{}'::jsonb OR kind = 7 AND amount > 0 AND balance >= amount AND original_fund_id IS NOT NULL AND original_fund_id < id AND recovery_parts IS NULL) OR order_id IS NULL AND withdrawal_id IS NOT NULL AND original_fund_id IS NULL AND recovery_parts IS NULL AND balance >= 0 AND frozen_balance >= 0 AND frozen_change = (- amount) AND (kind = 2 AND amount < 0 AND frozen_balance >= frozen_change OR kind = 3 AND amount > 0 AND balance >= amount) OR kind = 4 AND amount = 0 AND frozen_change < 0 AND balance >= 0 AND frozen_balance >= 0 AND withdrawal_id IS NOT NULL AND order_id IS NULL AND recovery_parts IS NULL AND original_fund_id IS NULL", name: "wallet_with_transfers"
  end

  create_table "group_notice_templates", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "enabled", default: false, null: false
    t.string "event", null: false
    t.integer "generation", default: 0, null: false
    t.jsonb "messages", null: false
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.index ["event"], name: "index_group_notice_templates_on_event", unique: true, where: "enabled"
  end

  create_table "hospitals", force: :cascade do |t|
    t.bigint "area_id", null: false
    t.string "name", limit: 200, null: false
    t.string "address", limit: 500, null: false
    t.decimal "longitude", precision: 10, scale: 7
    t.decimal "latitude", precision: 10, scale: 7
    t.integer "sort", default: 0, null: false
    t.boolean "enabled", default: false, null: false
    t.text "note"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["area_id", "name", "address"], name: "current_campus", unique: true, where: "(deleted_at IS NULL)"
    t.index ["area_id", "sort", "id"], name: "visible_hospitals", where: "(enabled AND (deleted_at IS NULL))"
    t.index ["area_id"], name: "index_hospitals_on_area_id"
    t.check_constraint "deleted_at IS NULL OR NOT enabled", name: "archived_hospitals_disabled"
    t.check_constraint "latitude IS NULL AND longitude IS NULL OR latitude IS NOT NULL AND longitude IS NOT NULL AND latitude >= '-90'::integer::numeric AND latitude <= 90::numeric AND longitude >= '-180'::integer::numeric AND longitude <= 180::numeric AND (longitude <> 0::numeric OR latitude <> 0::numeric)", name: "hospital_point"
  end

  create_table "links", force: :cascade do |t|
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
    t.index ["app_id", "link_type"], name: "index_links_unique_app_builtin", unique: true, where: "((app_id IS NOT NULL) AND ((link_type)::text = ANY ((ARRAY['bind_phone'::character varying, 'settings'::character varying, 'logout'::character varying])::text[])))"
    t.index ["app_id", "position", "status", "sort_order", "id"], name: "index_links_on_app_position_status_and_order"
    t.index ["link_type"], name: "index_links_unique_shared_builtin", unique: true, where: "((app_id IS NULL) AND ((link_type)::text = ANY ((ARRAY['bind_phone'::character varying, 'settings'::character varying, 'logout'::character varying])::text[])))"
    t.check_constraint "jsonb_typeof(params) = 'object'::text", name: "links_params_object"
    t.check_constraint "link_type::text = ANY (ARRAY['none'::character varying, 'page'::character varying, 'tab'::character varying, 'webview'::character varying, 'miniprogram'::character varying, 'contact'::character varying, 'location'::character varying, 'bind_phone'::character varying, 'settings'::character varying, 'logout'::character varying]::text[])", name: "links_type_valid"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'disabled'::character varying::text])", name: "links_status_valid"
  end

  create_table "logs", force: :cascade do |t|
    t.string "action", limit: 100, null: false
    t.bigint "actor_id"
    t.string "actor_type", limit: 50
    t.string "category", limit: 50, null: false
    t.string "correlation_id", limit: 100
    t.datetime "created_at", null: false
    t.jsonb "details", default: {}, null: false
    t.integer "duration_ms"
    t.string "error_class", limit: 150
    t.text "error_message"
    t.inet "ip_address"
    t.string "job_id", limit: 100
    t.string "level", limit: 20, default: "info", null: false
    t.string "request_id", limit: 100
    t.string "source", limit: 30, null: false
    t.string "status", limit: 20, null: false
    t.string "summary", limit: 500
    t.bigint "target_id"
    t.string "target_type", limit: 100
    t.text "user_agent"
    t.index "((details ->> 'appeal_no'::text))", name: "unique_review_appeal", unique: true, where: "((action)::text = 'appointment.review_appealed'::text)"
    t.index "((details ->> 'attempt_no'::text))", name: "unique_appointment_invitation", unique: true, where: "(((category)::text = 'appointment'::text) AND ((action)::text = 'appointment.invited'::text))"
    t.index "((details ->> 'complaint_no'::text))", name: "unique_appointment_complaint", unique: true, where: "((action)::text = 'appointment.complaint_submitted'::text)"
    t.index ["action"], name: "index_logs_on_action"
    t.index ["actor_type", "actor_id", "created_at", "id"], name: "index_logs_on_actor_history"
    t.index ["category"], name: "index_logs_on_category"
    t.index ["correlation_id"], name: "index_logs_on_correlation_id"
    t.index ["created_at"], name: "index_logs_on_created_at"
    t.index ["job_id"], name: "index_logs_on_job_id"
    t.index ["request_id"], name: "index_logs_on_request_id"
    t.index ["source"], name: "index_logs_on_source"
    t.index ["target_type", "target_id", "created_at", "id"], name: "index_logs_on_target_history"
  end

  create_table "marketing_events", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "app_id"
    t.bigint "coupon_id"
    t.bigint "pass_purchase_id"
    t.bigint "pass_card_id"
    t.bigint "pass_entry_id"
    t.bigint "actor_id"
    t.string "kind", null: false
    t.string "action", null: false
    t.string "number", null: false
    t.jsonb "facts", default: {}, null: false
    t.jsonb "result", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_marketing_events_on_actor_id"
    t.index ["app_id"], name: "index_marketing_events_on_app_id"
    t.index ["coupon_id"], name: "index_marketing_events_on_coupon_id"
    t.index ["kind", "action", "number"], name: "index_marketing_events_on_kind_and_action_and_number", unique: true
    t.index ["pass_card_id"], name: "index_marketing_events_on_pass_card_id"
    t.index ["pass_entry_id"], name: "index_marketing_events_on_pass_entry_id"
    t.index ["pass_purchase_id"], name: "index_marketing_events_on_pass_purchase_id"
    t.index ["user_id"], name: "index_marketing_events_on_user_id"
  end

  create_table "marketing_offers", force: :cascade do |t|
    t.string "kind", null: false
    t.string "name", null: false
    t.boolean "enabled", default: false, null: false
    t.integer "stock"
    t.integer "per_user"
    t.integer "lock_version", default: 0, null: false
    t.bigint "category_id"
    t.jsonb "terms", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_id"], name: "index_marketing_offers_on_category_id"
    t.check_constraint "kind::text = 'coupon'::text AND (stock IS NULL OR stock > 0) AND (per_user IS NULL OR per_user > 0) OR kind::text = 'plan'::text AND (stock IS NULL OR stock >= 0) AND (per_user IS NULL OR per_user > 0)", name: "valid_offer"
  end

  create_table "membership_events", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "actor_id"
    t.string "event_key", null: false
    t.string "action", null: false
    t.string "number"
    t.integer "version", null: false
    t.jsonb "details", default: {}, null: false
    t.jsonb "qualification"
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_membership_events_on_actor_id"
    t.index ["event_key"], name: "index_membership_events_on_event_key", unique: true
    t.index ["user_id", "id"], name: "membership_current", where: "(qualification IS NOT NULL)"
    t.index ["user_id"], name: "index_membership_events_on_user_id"
  end

  create_table "membership_records", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "parent_id"
    t.string "number", limit: 100, null: false
    t.string "kind", null: false
    t.string "state", null: false
    t.bigint "cents", default: 0, null: false
    t.jsonb "data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "app_id"
    t.jsonb "fee", default: {}, null: false
    t.string "payment_no", limit: 20
    t.jsonb "payment", default: {}, null: false
    t.bigint "paid"
    t.datetime "paid_at"
    t.datetime "expires_at"
    t.jsonb "refund", default: {}, null: false
    t.bigint "refunded", default: 0, null: false
    t.string "refund_status", default: "none", null: false
    t.index "((payment ->> 'mch_id'::text)), ((payment ->> 'transaction_no'::text))", name: "unique_fee_transaction", unique: true, where: "(payment_no IS NOT NULL)"
    t.index ["app_id"], name: "index_membership_records_on_app_id"
    t.index ["number"], name: "index_membership_records_on_number", unique: true
    t.index ["parent_id"], name: "index_membership_records_on_parent_id"
    t.index ["payment_no"], name: "index_membership_records_on_payment_no", unique: true, where: "(payment_no IS NOT NULL)"
    t.index ["user_id", "kind", "state"], name: "index_membership_records_on_user_id_and_kind_and_state"
    t.index ["user_id"], name: "index_membership_records_on_user_id"
    t.check_constraint "(kind::text = 'refund'::text) = (parent_id IS NOT NULL)", name: "membership_parent"
    t.check_constraint "cents >= 0 AND jsonb_typeof(data) = 'object'::text", name: "membership_amount"
    t.check_constraint "refunded >= 0 AND refunded <= COALESCE(paid, 0::bigint) AND (payment_no IS NULL OR payment_no::text ~ '^[0-9]{20}$'::text AND cents > 0 AND app_id IS NOT NULL AND kind::text = 'purchase'::text) AND (NOT refund ? 'items'::text OR jsonb_typeof(refund -> 'items'::text) = 'array'::text)", name: "membership_payment_balance"
  end

  create_table "notifications", force: :cascade do |t|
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
    t.index ["event"], name: "index_notifications_on_event"
    t.index ["idempotency_key"], name: "index_notifications_on_idempotency_key", unique: true
    t.index ["status", "scheduled_at"], name: "index_notifications_on_status_and_scheduled_at"
    t.index ["subject_type", "subject_id"], name: "index_notifications_on_subject_type_and_subject_id"
    t.check_constraint "attempt_count >= 0", name: "notifications_attempts_valid"
    t.check_constraint "jsonb_typeof(payload) = 'object'::text AND jsonb_typeof(response_data) = 'object'::text", name: "notifications_objects_required"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text])", name: "notifications_status_valid"
  end

  create_table "official_account_callbacks", force: :cascade do |t|
    t.bigint "app_id", null: false
    t.datetime "created_at", null: false
    t.string "digest", null: false
    t.text "message", null: false
    t.datetime "processed_at", precision: nil
    t.text "reply_xml"
    t.string "sender_digest", null: false
    t.datetime "updated_at", null: false
    t.index ["app_id", "digest"], name: "index_official_account_callbacks_on_app_id_and_digest", unique: true
    t.index ["app_id", "sender_digest"], name: "index_official_account_callbacks_on_app_id_and_sender_digest"
    t.index ["app_id"], name: "index_official_account_callbacks_on_app_id"
  end

  create_table "official_account_fan_events", force: :cascade do |t|
    t.bigint "app_id", null: false
    t.string "digest", null: false
    t.string "event", null: false
    t.datetime "occurred_at", null: false
    t.text "openid", null: false
    t.string "qr_scene"
    t.index ["app_id", "digest"], name: "index_official_account_fan_events_on_app_id_and_digest", unique: true
    t.index ["app_id"], name: "index_official_account_fan_events_on_app_id"
  end

  create_table "official_account_fan_syncs", force: :cascade do |t|
    t.bigint "app_id", null: false
    t.datetime "created_at", null: false
    t.string "error"
    t.integer "fan_count"
    t.bigint "operator_id", null: false
    t.string "state", default: "queued", null: false
    t.datetime "updated_at", null: false
    t.index ["app_id"], name: "index_official_account_fan_syncs_on_app_id"
    t.index ["app_id"], name: "one_active_fan_sync", unique: true, where: "((state)::text = ANY (ARRAY[('queued'::character varying)::text, ('running'::character varying)::text]))"
    t.index ["operator_id"], name: "index_official_account_fan_syncs_on_operator_id"
  end

  create_table "official_account_fans", force: :cascade do |t|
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
    t.index ["user_app_id"], name: "index_official_account_fans_on_user_app_id", unique: true
  end

  create_table "official_account_menus", force: :cascade do |t|
    t.bigint "app_id", null: false
    t.jsonb "buttons", default: [], null: false
    t.datetime "created_at", null: false
    t.jsonb "observed_buttons"
    t.jsonb "pending_buttons"
    t.integer "revision", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["app_id"], name: "index_official_account_menus_on_app_id", unique: true
  end

  create_table "official_account_qrcodes", force: :cascade do |t|
    t.bigint "app_id", null: false
    t.datetime "created_at", null: false
    t.string "name", limit: 60, null: false
    t.string "scene", limit: 64, null: false
    t.text "ticket", null: false
    t.datetime "updated_at", null: false
    t.text "url", null: false
    t.index ["app_id", "scene"], name: "index_official_account_qrcodes_on_app_id_and_scene", unique: true
    t.index ["app_id"], name: "index_official_account_qrcodes_on_app_id"
  end

  create_table "open_platform_accounts", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "created_via_app_id", null: false
    t.string "name", limit: 120, null: false
    t.string "open_appid", limit: 60, null: false
    t.bigint "operator_id", null: false
    t.datetime "updated_at", null: false
    t.index ["created_via_app_id"], name: "index_open_platform_accounts_on_created_via_app_id"
    t.index ["open_appid"], name: "index_open_platform_accounts_on_open_appid", unique: true
    t.index ["operator_id"], name: "index_open_platform_accounts_on_operator_id"
  end

  create_table "orders", force: :cascade do |t|
    t.string "order_no", limit: 40, null: false
    t.bigint "user_id", null: false
    t.bigint "app_id", null: false
    t.bigint "patient_id", null: false
    t.bigint "service_id", null: false
    t.bigint "area_id", null: false
    t.bigint "hospital_id"
    t.bigint "taker_id"
    t.string "idempotency_key", limit: 64, null: false
    t.string "request_digest", limit: 64, null: false
    t.string "status", limit: 30, null: false
    t.string "payment_status", limit: 20, null: false
    t.string "refund_status", limit: 20, null: false
    t.boolean "priced", null: false
    t.bigint "payable", null: false
    t.bigint "paid", default: 0, null: false
    t.bigint "refunded", default: 0, null: false
    t.datetime "scheduled_at"
    t.datetime "paid_at"
    t.datetime "completed_at"
    t.jsonb "snapshot", default: {}, null: false
    t.jsonb "details", default: {}, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "checkout"
    t.datetime "expires_at"
    t.string "payment_no", limit: 20
    t.jsonb "payment", default: {}, null: false
    t.jsonb "refund", default: {}, null: false
    t.index "((details ->> 'commission_payee_id'::text))", name: "commission_owner", where: "((status)::text = 'completed'::text)"
    t.index "((payment ->> 'channel'::text)), ((payment ->> 'mch_id'::text)), ((payment ->> 'transaction_no'::text))", name: "unique_appointment_transaction", unique: true, where: "((payment ->> 'transaction_no'::text) IS NOT NULL)"
    t.index ["app_id", "id"], name: "index_orders_on_app_id_and_id"
    t.index ["area_id", "scheduled_at"], name: "index_orders_on_area_id_and_scheduled_at"
    t.index ["expires_at", "id"], name: "appointment_payment_due", where: "((status)::text = 'pending_payment'::text)"
    t.index ["hospital_id"], name: "index_orders_on_hospital_id"
    t.index ["id"], name: "pending_appointment_invitations", where: "(((status)::text = 'pending_confirmation'::text) AND (((details #>> '{assignment,direct_pending}'::text[]) = 'true'::text) OR ((details #>> '{assignment,status}'::text[]) = 'invited'::text)))"
    t.index ["order_no"], name: "index_orders_on_order_no", unique: true
    t.index ["patient_id", "id"], name: "index_orders_on_patient_id_and_id"
    t.index ["payment_no"], name: "index_orders_on_payment_no", unique: true, where: "(payment_no IS NOT NULL)"
    t.index ["service_id", "id"], name: "index_orders_on_service_id_and_id"
    t.index ["status", "id"], name: "index_orders_on_status_and_id"
    t.index ["taker_id"], name: "index_orders_on_taker_id"
    t.index ["user_id", "id"], name: "index_orders_on_user_id_and_id"
    t.index ["user_id", "idempotency_key"], name: "index_orders_on_user_id_and_idempotency_key", unique: true
    t.check_constraint "(jsonb_typeof(snapshot -> 'item'::text) = 'object'::text AND jsonb_typeof(snapshot -> 'patient'::text) = 'object'::text AND jsonb_typeof(snapshot -> 'location'::text) = 'object'::text AND jsonb_typeof(details -> 'contact'::text) = 'object'::text AND (details #>> '{source,platform}'::text[]) = 'wechat'::text AND btrim(details #>> '{source,appid}'::text[]) <> ''::text) IS TRUE AND NOT jsonb_path_exists(snapshot, '$.**.\"id_number\"'::jsonpath) AND NOT jsonb_path_exists(snapshot, '$.**.\"insurance_number\"'::jsonpath) AND NOT jsonb_path_exists(details, '$.**.\"id_number\"'::jsonpath) AND NOT jsonb_path_exists(details, '$.**.\"insurance_number\"'::jsonpath)", name: "order_snapshot"
    t.check_constraint "(status::text = ANY (ARRAY['coordinating'::character varying, 'pending_payment'::character varying, 'pending_confirmation'::character varying, 'scheduled'::character varying, 'in_service'::character varying, 'pending_completion'::character varying, 'completed'::character varying, 'cancelled'::character varying, 'pending_settlement'::character varying]::text[])) AND (payment_status::text = ANY (ARRAY['unpaid'::character varying, 'paying'::character varying, 'paid'::character varying, 'covered'::character varying, 'closed'::character varying]::text[])) AND (refund_status::text = ANY (ARRAY['none'::character varying, 'processing'::character varying, 'partial'::character varying, 'full'::character varying]::text[])) AND (status::text = 'completed'::text) = (completed_at IS NOT NULL) AND ((status::text <> ALL (ARRAY['pending_confirmation'::character varying, 'scheduled'::character varying, 'in_service'::character varying, 'pending_completion'::character varying, 'completed'::character varying]::text[])) OR (payment_status::text = ANY (ARRAY['paid'::character varying, 'covered'::character varying]::text[]))) AND (status::text <> 'coordinating'::text OR NOT priced AND payment_status::text = 'unpaid'::text) AND (status::text <> 'pending_payment'::text OR priced AND payable > 0 AND (payment_status::text = ANY (ARRAY['unpaid'::character varying, 'paying'::character varying]::text[]))) AND (payment_status::text <> 'closed'::text OR status::text = 'cancelled'::text)", name: "order_states"
    t.check_constraint "btrim(order_no::text) <> ''::text AND btrim(idempotency_key::text) <> ''::text", name: "order_keys"
    t.check_constraint "checkout IS NULL AND expires_at IS NULL AND status::text <> 'pending_settlement'::text OR checkout IS NOT NULL AND jsonb_typeof(checkout) = 'object'::text AND checkout ? 'confirmed_at'::text AND checkout ? 'fingerprint'::text AND priced AND checkout ? 'payable'::text AND ((checkout ->> 'payable'::text)::bigint) = payable AND (status::text <> 'pending_payment'::text OR expires_at IS NOT NULL) AND (status::text <> 'pending_settlement'::text OR payable = 0 AND expires_at IS NULL AND payment_status::text = 'unpaid'::text)", name: "appointment_checkout"
    t.check_constraint "jsonb_typeof(payment) = 'object'::text AND (payment_no IS NULL AND (payment ->> 'transaction_no'::text) IS NULL AND NOT payment ? 'config_ref'::text OR payment_no IS NOT NULL AND payment_no::text ~ '^[0-9]{20}$'::text AND checkout IS NOT NULL AND expires_at IS NOT NULL AND payable > 0 AND ((payment ->> 'channel'::text) = 'wechat'::text AND ((payment ->> 'version'::text) = ANY (ARRAY['v2'::text, 'v3'::text])) AND (payment ->> 'mch_id'::text) ~ '^[0-9]{1,32}$'::text AND (payment ->> 'config_ref'::text) ~ '^[0-9a-f]{64}$'::text AND length(payment ->> 'appid'::text) > 0 AND length(payment ->> 'payer_id'::text) > 0) IS TRUE AND ((payment ->> 'transaction_no'::text) IS NULL OR (payment ->> 'transaction_no'::text) ~ '^[0-9]{1,64}$'::text) AND (payment_status::text <> 'paid'::text OR (payment ->> 'transaction_no'::text) IS NOT NULL))", name: "appointment_payment_identity"
    t.check_constraint "jsonb_typeof(refund) = 'object'::text AND (NOT refund ? 'items'::text OR jsonb_typeof(refund -> 'items'::text) = 'array'::text)", name: "order_refund_items"
    t.check_constraint "refunded >= 0 AND refunded <= paid AND paid <= payable AND (priced OR payable = 0 AND (payment_status::text = ANY (ARRAY['unpaid'::character varying, 'closed'::character varying]::text[]))) AND (payment_status::text <> 'paid'::text OR paid > 0 AND paid = payable AND paid_at IS NOT NULL) AND (payment_status::text = 'paid'::text OR paid = 0) AND (payment_status::text <> 'covered'::text OR priced AND payable = 0)", name: "order_totals"
  end

  create_table "pass_cards", force: :cascade do |t|
    t.bigint "pass_purchase_id", null: false
    t.bigint "holder_id", null: false
    t.datetime "activated_at"
    t.datetime "activate_by"
    t.datetime "expires_at"
    t.string "gift_key"
    t.datetime "gift_until"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["holder_id"], name: "index_pass_cards_on_holder_id"
    t.index ["pass_purchase_id"], name: "index_pass_cards_on_pass_purchase_id", unique: true
  end

  create_table "pass_entries", force: :cascade do |t|
    t.bigint "pass_card_id", null: false
    t.bigint "user_id", null: false
    t.string "kind", null: false
    t.string "state", null: false
    t.string "number", null: false
    t.string "bucket", null: false
    t.string "item"
    t.integer "units", null: false
    t.bigint "cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["kind", "number"], name: "index_pass_entries_on_kind_and_number", unique: true
    t.index ["pass_card_id"], name: "index_pass_entries_on_pass_card_id"
    t.index ["user_id"], name: "index_pass_entries_on_user_id"
    t.check_constraint "units > 0 AND cents >= 0 AND (kind::text = ANY (ARRAY['use'::character varying, 'refund'::character varying]::text[]))", name: "positive_pass_entry"
  end

  create_table "pass_purchases", force: :cascade do |t|
    t.bigint "marketing_offer_id", null: false
    t.bigint "user_id", null: false
    t.bigint "app_id"
    t.jsonb "snapshot", null: false
    t.string "state", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "number", null: false
    t.bigint "paid"
    t.datetime "paid_at"
    t.string "payment_no"
    t.jsonb "payment", default: {}, null: false
    t.jsonb "refund", default: {}, null: false
    t.bigint "refunded", default: 0, null: false
    t.string "refund_status", default: "none", null: false
    t.integer "lock_version", default: 0, null: false
    t.index "((payment ->> 'mch_id'::text)), ((payment ->> 'transaction_no'::text))", name: "unique_pass_transaction", unique: true
    t.index ["app_id"], name: "index_pass_purchases_on_app_id"
    t.index ["marketing_offer_id"], name: "index_pass_purchases_on_marketing_offer_id"
    t.index ["number"], name: "index_pass_purchases_on_number", unique: true
    t.index ["payment_no"], name: "index_pass_purchases_on_payment_no", unique: true
    t.index ["user_id"], name: "index_pass_purchases_on_user_id"
    t.check_constraint "refunded >= 0 AND refunded <= COALESCE(paid, 0::bigint) AND (NOT refund ? 'items'::text OR jsonb_typeof(refund -> 'items'::text) = 'array'::text)", name: "pass_transaction_balance"
  end

  create_table "patients", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", limit: 100, null: false
    t.integer "gender", limit: 2
    t.date "birthday"
    t.string "phone", limit: 30
    t.string "relationship", limit: 30
    t.jsonb "profile", default: {}, null: false
    t.text "id_number"
    t.text "insurance_number"
    t.bigint "id_revision", default: 0, null: false
    t.bigint "insurance_revision", default: 0, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "user_id"], name: "index_patients_on_id_and_user_id", unique: true
    t.index ["user_id", "deleted_at", "id"], name: "index_patients_on_user_id_and_deleted_at_and_id"
    t.index ["user_id"], name: "one_self_patient", unique: true, where: "((deleted_at IS NULL) AND ((relationship)::text = '本人'::text))"
    t.check_constraint "btrim(name::text) <> ''::text AND jsonb_typeof(profile) = 'object'::text", name: "patient_required_fields"
    t.check_constraint "id_number IS NULL OR (jsonb_typeof(id_number::jsonb -> 'p'::text) = 'string'::text AND jsonb_typeof(id_number::jsonb #> '{h,iv}'::text[]) = 'string'::text AND jsonb_typeof(id_number::jsonb #> '{h,at}'::text[]) = 'string'::text) IS TRUE", name: "encrypted_id_number"
    t.check_constraint "insurance_number IS NULL OR (jsonb_typeof(insurance_number::jsonb -> 'p'::text) = 'string'::text AND jsonb_typeof(insurance_number::jsonb #> '{h,iv}'::text[]) = 'string'::text AND jsonb_typeof(insurance_number::jsonb #> '{h,at}'::text[]) = 'string'::text) IS TRUE", name: "encrypted_insurance_number"
  end

  create_table "point_operations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "actor_id"
    t.bigint "reference_id"
    t.string "number", limit: 100, null: false
    t.string "source", limit: 100, null: false
    t.string "kind", limit: 100, null: false
    t.string "platform", limit: 100, null: false
    t.string "appid"
    t.bigint "order_id"
    t.string "operation_key", limit: 100, null: false
    t.string "fingerprint", limit: 64, null: false
    t.integer "amount", null: false
    t.datetime "deadline"
    t.datetime "paid_at"
    t.text "remark", null: false
    t.jsonb "allocation", default: {}, null: false
    t.jsonb "discarded", default: {}, null: false
    t.jsonb "extensions", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_point_operations_on_actor_id"
    t.index ["kind", "source", "number"], name: "index_point_operations_on_kind_and_source_and_number", unique: true
    t.index ["operation_key"], name: "index_point_operations_on_operation_key", unique: true
    t.index ["reference_id"], name: "one_point_correction", unique: true, where: "((kind)::text = ANY (ARRAY[('manual_add'::character varying)::text, ('manual_sub'::character varying)::text]))"
    t.index ["reference_id"], name: "one_point_hold_outcome", unique: true, where: "((kind)::text = ANY (ARRAY[('release'::character varying)::text, ('spend'::character varying)::text]))"
    t.index ["user_id", "id"], name: "index_point_operations_on_user_id_and_id", unique: true
    t.index ["user_id"], name: "index_point_operations_on_user_id"
    t.check_constraint "amount > 0 AND btrim(remark) <> ''::text", name: "positive_point_request"
    t.check_constraint "kind::text = ANY (ARRAY['grant'::character varying, 'manual_add'::character varying, 'manual_sub'::character varying, 'hold'::character varying, 'release'::character varying, 'spend'::character varying, 'return'::character varying, 'revoke'::character varying, 'expire'::character varying, 'waive'::character varying]::text[])", name: "known_point_event"
  end

  create_table "points", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "point_operation_id", null: false
    t.bigint "source_id"
    t.bigint "order_id"
    t.string "kind", limit: 30, null: false
    t.integer "points", null: false
    t.integer "balance", null: false
    t.datetime "expires_at"
    t.string "idempotency_key", limit: 100, null: false
    t.text "remark", null: false
    t.datetime "created_at", null: false
    t.index ["expires_at", "user_id"], name: "index_points_on_expires_at_and_user_id", where: "(expires_at IS NOT NULL)"
    t.index ["idempotency_key"], name: "index_points_on_idempotency_key", unique: true
    t.index ["point_operation_id", "source_id"], name: "index_points_on_point_operation_id_and_source_id", unique: true
    t.index ["point_operation_id"], name: "index_points_on_point_operation_id"
    t.index ["source_id"], name: "index_points_on_source_id"
    t.index ["user_id", "id"], name: "index_points_on_user_id_and_id", unique: true
    t.index ["user_id"], name: "index_points_on_user_id"
    t.check_constraint "(kind::text = ANY (ARRAY['manual_add'::character varying, 'grant'::character varying]::text[])) AND points > 0 AND source_id IS NULL OR kind::text = 'return'::text AND points > 0 AND source_id IS NOT NULL OR (kind::text = ANY (ARRAY['expire'::character varying, 'manual_sub'::character varying, 'revoke'::character varying, 'spend'::character varying, 'waive'::character varying]::text[])) AND points < 0 AND source_id IS NOT NULL AND expires_at IS NULL", name: "point_direction_and_source"
    t.check_constraint "balance >= 0 OR (kind::text = ANY (ARRAY['revoke'::character varying::text, 'grant'::character varying::text, 'manual_add'::character varying::text, 'return'::character varying::text]))", name: "point_debt_limit"
  end

  create_table "posters", force: :cascade do |t|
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
    t.index ["app_id"], name: "index_posters_on_app_id"
    t.index ["official_account_qrcode_id"], name: "index_posters_on_official_account_qrcode_id"
  end

  create_table "reviews", force: :cascade do |t|
    t.bigint "order_id", null: false
    t.bigint "taker_id", null: false
    t.bigint "worker_id", null: false
    t.integer "direction", null: false
    t.integer "version", null: false
    t.integer "rating", null: false
    t.integer "status", null: false
    t.text "content"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["order_id", "direction"], name: "index_reviews_on_order_id_and_direction", unique: true
    t.index ["taker_id", "id"], name: "public_taker_reviews", where: "((direction = 1) AND (status = 1))"
    t.check_constraint "(direction = ANY (ARRAY[1, 2])) AND rating >= 1 AND rating <= 5 AND (status = ANY (ARRAY[0, 1, 2, 3])) AND version > 0", name: "review_terms"
  end

  create_table "service_skills", force: :cascade do |t|
    t.bigint "service_id", null: false
    t.bigint "skill_id", null: false
    t.integer "group_no", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["service_id", "group_no", "skill_id"], name: "index_service_skills_on_service_id_and_group_no_and_skill_id", unique: true
    t.index ["service_id"], name: "index_service_skills_on_service_id"
    t.index ["skill_id"], name: "index_service_skills_on_skill_id"
    t.check_constraint "group_no > 0", name: "positive_skill_group"
  end

  create_table "services", force: :cascade do |t|
    t.bigint "category_id", null: false
    t.string "code", null: false
    t.string "name", null: false
    t.string "location_type", default: "hospital", null: false
    t.integer "duration"
    t.bigint "price", null: false
    t.bigint "original_price"
    t.boolean "enabled", default: false, null: false
    t.boolean "recommend", default: false, null: false
    t.integer "sort", default: 0, null: false
    t.text "note"
    t.jsonb "details", default: {}, null: false
    t.jsonb "rules", default: {}, null: false
    t.datetime "deleted_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_id"], name: "index_services_on_category_id"
    t.index ["code"], name: "index_services_on_code", unique: true
    t.index ["enabled", "sort", "id"], name: "index_services_on_enabled_and_sort_and_id"
    t.check_constraint "(location_type::text = ANY (ARRAY['hospital'::character varying, 'home'::character varying]::text[])) AND length(TRIM(BOTH FROM name)) > 0 AND code::text ~ '^[a-zA-Z0-9_.-]{1,100}$'::text", name: "service_identity"
    t.check_constraint "NOT enabled OR duration IS NOT NULL AND deleted_at IS NULL", name: "open_service"
    t.check_constraint "price > 0 AND original_price > 0 AND duration > 0", name: "positive_service_values"
  end

  create_table "settings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "description", limit: 255
    t.string "key", limit: 100, null: false
    t.jsonb "settings", default: {}, null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_settings_on_key", unique: true
    t.check_constraint "NOT starts_with(key::text, 'wechat_pay_profile:'::text) OR settings ?& ARRAY['merchant_id'::text, 'version'::text, 'notify_origin'::text] AND (settings - ARRAY['merchant_id'::text, 'version'::text, 'notify_origin'::text]) = '{}'::jsonb", name: "wechat_pay_profile_metadata_only"
    t.check_constraint "jsonb_typeof(settings) = 'object'::text", name: "settings_object_required"
    t.check_constraint "key::text <> 'booking'::text OR NOT settings ? 'patient_limit'::text OR (jsonb_typeof(settings -> 'patient_limit'::text) = 'number'::text AND (settings ->> 'patient_limit'::text) ~ '^[1-9][0-9]*$'::text AND ((settings ->> 'patient_limit'::text)::numeric) <= 2147483647::numeric) IS TRUE", name: "booking_patient_limit"
  end

  create_table "skills", force: :cascade do |t|
    t.string "name", limit: 100, null: false
    t.integer "kind", limit: 2, null: false
    t.jsonb "rules", default: {}, null: false
    t.boolean "enabled", default: true, null: false
    t.integer "sort", default: 0, null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["kind", "name"], name: "index_skills_on_kind_and_name", unique: true
    t.check_constraint "(kind = ANY (ARRAY[1, 2])) AND length(TRIM(BOTH FROM name)) > 0 AND jsonb_typeof(rules) = 'object'::text", name: "skill_definition"
  end

  create_table "taker_skills", force: :cascade do |t|
    t.bigint "taker_id", null: false
    t.bigint "skill_id", null: false
    t.integer "status", limit: 2, default: 0, null: false
    t.jsonb "details", default: {}, null: false
    t.datetime "expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "skill_expiry", where: "((status = 1) AND (expires_at IS NOT NULL))"
    t.index ["skill_id", "status", "taker_id"], name: "taker_qualification"
    t.index ["taker_id", "skill_id"], name: "index_taker_skills_on_taker_id_and_skill_id", unique: true
    t.check_constraint "status >= 0 AND status <= 3", name: "taker_skill_status"
  end

  create_table "takers", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "area_id", null: false
    t.string "name", limit: 100, null: false
    t.string "nickname", limit: 100, null: false
    t.string "phone", limit: 30, null: false
    t.integer "gender", limit: 2
    t.jsonb "profile", default: {}, null: false
    t.jsonb "audit", default: {}, null: false
    t.datetime "applied_at"
    t.boolean "recommend", default: false, null: false
    t.integer "status", limit: 2, default: 0, null: false
    t.integer "sort", default: 0, null: false
    t.text "note"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "staff_epoch", default: 0, null: false
    t.index ["area_id", "status"], name: "taker_area"
    t.index ["user_id"], name: "live_taker", unique: true, where: "((user_id IS NOT NULL) AND (deleted_at IS NULL))"
    t.check_constraint "jsonb_typeof(profile) = 'object'::text AND jsonb_typeof(audit) = 'object'::text AND jsonb_typeof(COALESCE(profile -> 'area_ids'::text, '[]'::jsonb)) = 'array'::text", name: "taker_profile"
    t.check_constraint "status >= 0 AND status <= 4", name: "taker_status"
  end

  create_table "user_apps", force: :cascade do |t|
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
    t.jsonb "role_sessions", default: {}, null: false
    t.index ["provider", "appid", "openid"], name: "index_user_apps_on_provider_and_appid_and_openid", unique: true
    t.index ["provider", "unionid"], name: "index_user_apps_on_provider_and_unionid"
    t.index ["user_id", "provider", "appid"], name: "index_user_apps_on_user_id_and_provider_and_appid", unique: true
    t.index ["user_id"], name: "index_user_apps_on_user_id"
    t.check_constraint "(status::text = ANY (ARRAY['active'::character varying::text, 'disabled'::character varying::text])) AND sign_in_count >= 0", name: "valid_user_app"
    t.check_constraint "jsonb_typeof(first_entry) = 'object'::text", name: "user_app_first_entry_object"
    t.check_constraint "jsonb_typeof(role_sessions) = 'object'::text", name: "user_app_role_sessions_object"
    t.check_constraint "jsonb_typeof(sessions) = 'object'::text", name: "user_app_sessions_object"
  end

  create_table "users", force: :cascade do |t|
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
    t.integer "points", default: 0, null: false
    t.bigint "balance", default: 0, null: false
    t.bigint "frozen_balance", default: 0, null: false
    t.index ["id"], name: "users_pending_ip_location", where: "((login_profile ? 'first_ip'::text) AND (NOT (login_profile ? 'region'::text)))"
    t.index ["user_no"], name: "index_users_on_user_no", unique: true
    t.check_constraint "(platform::text = ANY (ARRAY['wechat'::character varying, 'douyin'::character varying]::text[])) AND (status::text = ANY (ARRAY['active'::character varying, 'disabled'::character varying, 'cancelled'::character varying]::text[])) AND user_no::text ~ '^[1-9][0-9]{7}$'::text", name: "valid_terminal_user"
    t.check_constraint "balance >= 0 AND frozen_balance >= 0", name: "nonnegative_wallet"
    t.check_constraint "jsonb_typeof(login_profile) = 'object'::text", name: "user_login_profile_object"
  end

  create_table "wechat_notification_events", force: :cascade do |t|
    t.bigint "app_id", null: false
    t.datetime "created_at", null: false
    t.integer "error_code"
    t.string "event_key", null: false
    t.string "kind", null: false
    t.text "message", null: false
    t.string "status", null: false
    t.datetime "updated_at", null: false
    t.index ["app_id", "event_key"], name: "index_wechat_notification_events_on_app_id_and_event_key", unique: true
    t.index ["app_id"], name: "index_wechat_notification_events_on_app_id"
    t.index ["status", "id"], name: "index_wechat_notification_events_on_status_and_id"
  end

  create_table "wechat_plugin_updates", force: :cascade do |t|
    t.bigint "app_id", null: false
    t.boolean "confirmed", default: false, null: false
    t.datetime "created_at", null: false
    t.string "plugin_appid", null: false
    t.datetime "updated_at", null: false
    t.string "version", null: false
    t.index ["app_id", "plugin_appid"], name: "index_wechat_plugin_updates_on_app_id_and_plugin_appid", unique: true
    t.index ["app_id"], name: "index_wechat_plugin_updates_on_app_id"
  end

  create_table "withdrawals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "app_id", null: false
    t.string "withdrawal_no", limit: 20, null: false
    t.string "request_key", limit: 64, null: false
    t.bigint "amount", null: false
    t.bigint "fee", null: false
    t.integer "status", default: 0, null: false
    t.jsonb "details", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "lock_version", default: 0, null: false
    t.bigint "reviewer_id"
    t.bigint "handler_id"
    t.datetime "reviewed_at"
    t.datetime "started_at"
    t.datetime "paid_at"
    t.string "transfer_no"
    t.string "proof_digest"
    t.index ["app_id"], name: "index_withdrawals_on_app_id"
    t.index ["handler_id"], name: "index_withdrawals_on_handler_id"
    t.index ["id", "user_id"], name: "index_withdrawals_on_id_and_user_id", unique: true
    t.index ["proof_digest"], name: "index_withdrawals_on_proof_digest", unique: true
    t.index ["reviewer_id"], name: "index_withdrawals_on_reviewer_id"
    t.index ["transfer_no"], name: "index_withdrawals_on_transfer_no", unique: true
    t.index ["user_id", "created_at"], name: "index_withdrawals_on_user_id_and_created_at"
    t.index ["user_id", "request_key"], name: "index_withdrawals_on_user_id_and_request_key", unique: true
    t.index ["user_id"], name: "index_withdrawals_on_user_id"
    t.index ["withdrawal_no"], name: "index_withdrawals_on_withdrawal_no", unique: true
    t.check_constraint "(jsonb_typeof(details -> 'rules'::text) = 'object'::text AND length(details #>> '{account,encrypted_ref}'::text[]) > 0 AND length(details #>> '{account,channel}'::text[]) > 0 AND (status = ANY (ARRAY[0, 1, 2, 3, 4, 5, 6])) AND (status = 6) = (length(COALESCE(details ->> 'withdrawn_at'::text, ''::text)) > 0) AND (status = ANY (ARRAY[1, 2, 3, 4, 5])) = (reviewer_id IS NOT NULL) AND (reviewer_id IS NOT NULL) = (reviewed_at IS NOT NULL) AND (status = ANY (ARRAY[2, 4, 5])) = (handler_id IS NOT NULL) AND (handler_id IS NOT NULL) = (started_at IS NOT NULL) AND (status = ANY (ARRAY[3, 4])) = (length(COALESCE(details ->> 'reason'::text, ''::text)) > 0) AND (status = 2) = (paid_at IS NOT NULL) AND (status = 2) = (transfer_no IS NOT NULL) AND (status = 2) = (proof_digest IS NOT NULL) AND (status = 2) = (details ? 'proof_id'::text) AND (status <> 2 OR length(TRIM(BOTH FROM transfer_no)) > 0 AND length(proof_digest::text) = 64 AND ((details ->> 'proof_id'::text)::bigint) > 0 AND ((details ->> 'net_cents'::text)::bigint) = (amount - fee))) IS TRUE", name: "withdrawal_processing"
    t.check_constraint "amount > fee AND fee >= 0 AND withdrawal_no::text ~ '^[0-9]{20}$'::text", name: "withdrawal_terms"
  end

  add_foreign_key "account_closures", "user_apps"
  add_foreign_key "account_closures", "users"
  add_foreign_key "account_handovers", "user_apps"
  add_foreign_key "account_handovers", "users", column: "from_user_id"
  add_foreign_key "account_handovers", "users", column: "to_user_id"
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "app_authorizations", "admins", column: "initiator_id"
  add_foreign_key "app_authorizations", "apps"
  add_foreign_key "apps", "open_platform_accounts"
  add_foreign_key "areas", "areas", column: "parent_id", on_delete: :restrict
  add_foreign_key "categories", "categories", column: "parent_id"
  add_foreign_key "coupons", "apps"
  add_foreign_key "coupons", "coupons", column: "replacement_for_id"
  add_foreign_key "coupons", "marketing_offers"
  add_foreign_key "coupons", "users"
  add_foreign_key "favorites", "services"
  add_foreign_key "favorites", "takers"
  add_foreign_key "favorites", "users"
  add_foreign_key "funds", "funds", column: "original_fund_id"
  add_foreign_key "funds", "orders"
  add_foreign_key "funds", "users"
  add_foreign_key "funds", "withdrawals", column: ["withdrawal_id", "user_id"], primary_key: ["id", "user_id"]
  add_foreign_key "hospitals", "areas", on_delete: :restrict
  add_foreign_key "links", "apps", on_delete: :restrict
  add_foreign_key "marketing_events", "admins", column: "actor_id"
  add_foreign_key "marketing_events", "apps"
  add_foreign_key "marketing_events", "coupons"
  add_foreign_key "marketing_events", "pass_cards"
  add_foreign_key "marketing_events", "pass_entries"
  add_foreign_key "marketing_events", "pass_purchases"
  add_foreign_key "marketing_events", "users"
  add_foreign_key "marketing_offers", "categories"
  add_foreign_key "membership_events", "admins", column: "actor_id"
  add_foreign_key "membership_events", "users"
  add_foreign_key "membership_records", "apps"
  add_foreign_key "membership_records", "membership_records", column: "parent_id"
  add_foreign_key "membership_records", "users"
  add_foreign_key "official_account_callbacks", "apps"
  add_foreign_key "official_account_fan_events", "apps"
  add_foreign_key "official_account_fan_syncs", "admins", column: "operator_id"
  add_foreign_key "official_account_fan_syncs", "apps"
  add_foreign_key "official_account_fans", "user_apps"
  add_foreign_key "official_account_menus", "apps"
  add_foreign_key "official_account_qrcodes", "apps"
  add_foreign_key "open_platform_accounts", "admins", column: "operator_id"
  add_foreign_key "open_platform_accounts", "apps", column: "created_via_app_id"
  add_foreign_key "orders", "apps"
  add_foreign_key "orders", "areas"
  add_foreign_key "orders", "hospitals"
  add_foreign_key "orders", "patients"
  add_foreign_key "orders", "patients", column: ["patient_id", "user_id"], primary_key: ["id", "user_id"]
  add_foreign_key "orders", "services"
  add_foreign_key "orders", "takers"
  add_foreign_key "orders", "users"
  add_foreign_key "pass_cards", "pass_purchases"
  add_foreign_key "pass_cards", "users", column: "holder_id"
  add_foreign_key "pass_entries", "pass_cards"
  add_foreign_key "pass_entries", "users"
  add_foreign_key "pass_purchases", "apps"
  add_foreign_key "pass_purchases", "marketing_offers"
  add_foreign_key "pass_purchases", "users"
  add_foreign_key "patients", "users"
  add_foreign_key "point_operations", "admins", column: "actor_id", on_delete: :restrict
  add_foreign_key "point_operations", "point_operations", column: ["user_id", "reference_id"], primary_key: ["user_id", "id"], on_delete: :restrict
  add_foreign_key "point_operations", "users", on_delete: :restrict
  add_foreign_key "points", "point_operations", column: ["user_id", "point_operation_id"], primary_key: ["user_id", "id"], on_delete: :restrict
  add_foreign_key "points", "points", column: ["user_id", "source_id"], primary_key: ["user_id", "id"], on_delete: :restrict
  add_foreign_key "points", "users", on_delete: :restrict
  add_foreign_key "posters", "apps"
  add_foreign_key "posters", "official_account_qrcodes"
  add_foreign_key "reviews", "orders"
  add_foreign_key "reviews", "takers"
  add_foreign_key "reviews", "users", column: "worker_id"
  add_foreign_key "service_skills", "services"
  add_foreign_key "service_skills", "skills"
  add_foreign_key "services", "categories"
  add_foreign_key "taker_skills", "skills"
  add_foreign_key "taker_skills", "takers"
  add_foreign_key "takers", "areas"
  add_foreign_key "takers", "users"
  add_foreign_key "user_apps", "apps", column: ["provider", "appid"], primary_key: ["provider", "appid"]
  add_foreign_key "user_apps", "users"
  add_foreign_key "wechat_notification_events", "apps"
  add_foreign_key "wechat_plugin_updates", "apps", on_delete: :cascade
  add_foreign_key "withdrawals", "admins", column: "handler_id"
  add_foreign_key "withdrawals", "admins", column: "reviewer_id"
  add_foreign_key "withdrawals", "apps"
  add_foreign_key "withdrawals", "users"
end
