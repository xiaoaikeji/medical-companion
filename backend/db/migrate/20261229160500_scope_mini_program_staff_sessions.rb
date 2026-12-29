class ScopeMiniProgramStaffSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :user_apps, :role_sessions, :jsonb, default: {}, null: false
    add_check_constraint :user_apps, "jsonb_typeof(role_sessions) = 'object'", name: "user_app_role_sessions_object"
    add_column :apps, :staff_epoch, :bigint, default: 0, null: false
    add_column :takers, :staff_epoch, :bigint, default: 0, null: false
  end
end
