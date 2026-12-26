class IndexAppointmentComplaints < ActiveRecord::Migration[8.1]
  def up
    # One immutable submission receipt per complaint, including across orders.
    add_index :logs, "(details->>'complaint_no')", name: :unique_appointment_complaint,
      unique: true, where: "action = 'appointment.complaint_submitted'"
  end

  def down
    if select_value("SELECT 1 FROM logs WHERE action = 'appointment.complaint_submitted' LIMIT 1") ||
        select_value("SELECT 1 FROM orders WHERE jsonb_typeof(details->'complaints') = 'object' AND details->'complaints' <> '{}'::jsonb LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "请保留投诉编号和处理记录，先核实已有关联业务"
    end
    remove_index :logs, name: :unique_appointment_complaint
  end
end
