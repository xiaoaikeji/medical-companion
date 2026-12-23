module Appointments
  # Caller holds the patient/account locks. The only supported mutation is
  # removal of individual grants during a correction. No assignment is trusted
  # until the dispatch and identity integrations can verify the actual attempt.
  class PatientOrders
    def lock_dependencies!(patient:)
      open_orders = scope_for(patient).lock.exists?
      [ open_orders, nil ] # no verified patient-bound benefits source yet
    end

    def lock_open_for!(patient:)
      scope_for(patient).lock.order(:id).map { |order| facts(order) }
    end

    def lock_current!(id) = facts(Order.lock.find(id))
    def current_taker?(_identity, _taker) = false

    def replace_materials!(fact, data)
      order = Order.unfinished.lock.find_by!(id: fact.id, user_id: fact.user_id, patient_id: fact.patient_id)
      raise Patients::Conflict, "订单资料已变化" unless order.lock_version == fact.version

      prior = order.details.fetch("materials")
      allowed = data["authorized_documents"]
      raise Patients::Denied unless Patients::OrderAccess.types?(allowed) && (allowed - prior.fetch("authorized_documents")).empty?

      removed = prior.fetch("authorized_documents") - allowed
      expected = prior.merge("authorized_documents" => allowed, "revisions" => prior.fetch("revisions").except(*removed.map(&:to_s)))
      raise Patients::Denied if removed.empty? || data != expected

      order.update!(details: order.details.merge("materials" => expected))
    end

    private

    def scope_for(patient) = Order.unfinished.where(patient_id: patient.id, user_id: patient.user_id)

    def facts(order)
      Patients::OrderAccess::Facts.new(id: order.id, version: order.lock_version, user_id: order.user_id,
        patient_id: order.patient_id, service_id: order.service_id, hospital_id: order.hospital_id,
        campus_id: order.hospital_id, location_revision: order.details.fetch("location_revision", 0),
        taker_id: order.taker_id, taker_user_id: nil, attempt_no: nil, assignment: nil,
        status: order.status, ended_at: order.completed_at, eligible: false, materials: order.details["materials"])
    end
  end
end
