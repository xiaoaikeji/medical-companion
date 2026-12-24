module Appointments
  # The buyer, patient and current order are locked by the caller. Material
  # permissions are bound to the location and the exact accepted round.
  class PatientOrders
    def lock_dependencies!(patient:)
      open_orders = scope_for(patient).lock.exists?
      [ open_orders, nil ] # no verified patient-bound benefits source yet
    end

    def lock_open_for!(patient:)
      scope_for(patient).lock.order(:id).map { |order| self.class.facts(order) }
    end

    def lock_current!(id) = self.class.facts(Order.lock.find(id))
    def current_taker?(identity, taker) = InvitationAccess.verified?(identity, taker)

    def self.fulfillment_scope(order, fact = facts(order))
      [ *fact.assignment_key, order.details.fetch("arrangement_revision", 0), order.scheduled_at.iso8601(6), order.area_id ]
    end

    def self.facts(order)
      data = order.assignment
      fact = Patients::OrderAccess::Facts.new(id: order.id, version: order.lock_version, user_id: order.user_id,
        patient_id: order.patient_id, service_id: order.service_id, hospital_id: order.hospital_id,
        campus_id: order.hospital_id, location_revision: order.details.fetch("location_revision", 0),
        taker_id: order.taker_id, taker_user_id: data["taker_user_id"], attempt_no: data["attempt_no"], assignment: data["status"],
        status: order.status, ended_at: order.details.dig("fulfillment", "ended_at") || order.completed_at,
        eligible: false, materials: order.details["materials"])
      return fact unless order.status.in?(%w[pending_confirmation scheduled in_service]) && order.scheduled_at &&
        Dispatch.cleared?(order) && data["status"] == "accepted" && data["accepted_at"] && order.taker_id &&
        data["invited_taker_id"] == order.taker_id && data["taker_user_id"] != order.user_id &&
        data["attempt_no"].present? && data["accepted_scope"] == fact.assignment_key

      fact.with(eligible: true)
    end

    def replace_materials!(fact, data, session: nil)
      order = Order.unfinished.lock.find_by!(id: fact.id, user_id: fact.user_id, patient_id: fact.patient_id)
      raise Patients::Conflict, "订单资料已变化" unless order.lock_version == fact.version

      prior = order.details.fetch("materials")
      allowed = data["authorized_documents"]
      raise Patients::Denied unless Patients::OrderAccess.types?(allowed)
      current = self.class.facts(order)
      if session
        raise Patients::Denied unless session.is_a?(Patients::Session) && current.eligible && prior["scope"] == current.scope &&
          data["assignment"] == current.assignment_key && current == fact
        session.transaction { |owner| raise Patients::Denied unless owner.id == current.user_id }
        raise Patients::Denied unless (allowed - prior.fetch("view_documents")).empty? &&
          data.except("authorized_documents", "assignment", "revisions") == prior.except("authorized_documents", "assignment", "revisions")
      else
        removed = prior.fetch("authorized_documents") - allowed
        expected = prior.merge("authorized_documents" => prior["authorized_documents"] - removed,
          "revisions" => prior.fetch("revisions").except(*removed.map(&:to_s)))
        raise Patients::Denied if removed.empty? || data != expected
      end

      order.update!(details: order.details.merge("materials" => data))
      Materials.refresh!(order) if Materials.open?(order)
      true
    end

    def refresh_open!(patient:)
      scope_for(patient).where("details ? 'materials'").order(:id).lock.each do |order|
        Materials.refresh!(order) if Materials.open?(order)
      end
    end

    private

    def scope_for(patient) = Order.unfinished.where(patient_id: patient.id, user_id: patient.user_id)
  end
end
