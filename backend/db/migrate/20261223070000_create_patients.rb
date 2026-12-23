class CreatePatients < ActiveRecord::Migration[8.1]
  def up
    create_table :patients do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.string :name, limit: 100, null: false
      t.integer :gender, limit: 2
      t.date :birthday
      t.string :phone, limit: 30
      t.string :relationship, limit: 30
      t.jsonb :profile, null: false, default: {}
      t.text :id_number
      t.text :insurance_number
      t.bigint :id_revision, null: false, default: 0
      t.bigint :insurance_revision, null: false, default: 0
      t.integer :lock_version, null: false, default: 0
      t.datetime :deleted_at
      t.timestamps

      # Reject plaintext even on writes bypassing the Active Record encrypted types.
      %w[id_number insurance_number].each do |field|
        t.check_constraint <<~SQL.squish, name: "encrypted_#{field}"
          #{field} IS NULL OR
          (jsonb_typeof(#{field}::jsonb->'p') = 'string' AND
           jsonb_typeof(#{field}::jsonb#>'{h,iv}') = 'string' AND
           jsonb_typeof(#{field}::jsonb#>'{h,at}') = 'string') IS TRUE
        SQL
      end

      t.index [ :user_id, :deleted_at, :id ]
      t.index :user_id, unique: true, where: "deleted_at IS NULL AND relationship = '本人'", name: "one_self_patient"
      t.index [ :id, :user_id ], unique: true
      t.check_constraint "btrim(name) <> '' AND jsonb_typeof(profile) = 'object'", name: "patient_required_fields"
    end
    add_check_constraint :settings, <<~SQL.squish, name: "booking_patient_limit"
      key <> 'booking' OR NOT (settings ? 'patient_limit') OR
      (jsonb_typeof(settings->'patient_limit') = 'number' AND
       settings->>'patient_limit' ~ '^[1-9][0-9]*$' AND (settings->>'patient_limit')::numeric <= 2147483647) IS TRUE
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "请先保全服务对象档案" if select_value("SELECT EXISTS(SELECT 1 FROM patients)")

    remove_check_constraint :settings, name: "booking_patient_limit"
    drop_table :patients
  end
end
