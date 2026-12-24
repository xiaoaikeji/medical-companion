class IndexAppointmentInvitations < ActiveRecord::Migration[8.1]
  def change
    add_index :logs, "(details->>'attempt_no')", unique: true, name: "unique_appointment_invitation",
      where: "category = 'appointment' AND action = 'appointment.invited'"
    add_index :orders, :id, name: "pending_appointment_invitations",
      where: "status = 'pending_confirmation' AND (details#>>'{assignment,direct_pending}' = 'true' OR details#>>'{assignment,status}' = 'invited')"
  end
end
