module Appointments
  # The worker proof is scoped to the locked session and the assigned person.
  class InvitationAccess
    def self.with_invitation(session, id, attempt, write: false)
      raise Patients::Denied unless session.is_a?(Patients::Session)

      session.transaction do |user, identity|
        scope = Order.where(id: Directory.id(id), taker_id: Taker.live.where(user_id: user.id).select(:id))
        buyer, patient = scope.pick(:user_id, :patient_id)
        raise Patients::Denied unless buyer && buyer != user.id
        User.lock("FOR SHARE NOWAIT").find_by!(id: buyer, status: "active")
        Patient.active.lock("FOR SHARE NOWAIT").find_by!(id: patient, user_id: buyer)
        mode = write ? "FOR UPDATE NOWAIT" : "FOR SHARE NOWAIT"
        order = scope.lock(mode).find_by!(user_id: buyer, patient_id: patient)
        person = Taker.live.lock(mode).find_by!(id: order.taker_id, user_id: user.id, status: 1)
        unless Dispatch.settled?(order) && order.active_invitation?(attempt) &&
            user.id == order.assignment["taker_user_id"] && verified?(identity, person)
          raise Patients::Denied
        end
        yield order, person
      end
    rescue ActiveRecord::RecordNotFound, ActiveRecord::LockWaitTimeout
      raise Patients::Denied
    end

    def self.verified?(identity, person)
      identity.user_id == person.user_id && current_worker?(identity, person) == true
    end

    def self.read(session, id:, attempt:)
      with_invitation(session, id, attempt) do |order, _|
        first = order.snapshot.dig("patient", "name").to_s.first
        { attempt_no: attempt, version: order.lock_version, deadline: order.invitation_due, service: order.item["name"],
          start_at: order.scheduled_at, area: order.location["area"],
          hospital: (order.location["hospital"] if order.hospital_id), patient: first&.match?(/\p{L}/) ? "#{first}＊＊" : "＊＊",
          commission: estimate(order) }.compact
      end
    end

    def self.assigned(session, id:, attempt:)
      raise Patients::Denied unless session.is_a?(Patients::Session)

      session.transaction do |user, identity|
        order = Order.lock("FOR SHARE NOWAIT").find(Directory.id(id))
        fact = PatientOrders.facts(order)
        raise Patients::Denied unless fact.eligible && fact.attempt_no == attempt && fact.taker_user_id == user.id

        person = Taker.live.lock("FOR SHARE NOWAIT").find_by!(id: fact.taker_id, user_id: user.id, status: [ 1, 4 ])
        raise Patients::Denied unless verified?(identity, person)
        User.lock("FOR SHARE NOWAIT").find_by!(id: order.user_id, status: "active")
        Patient.active.lock("FOR SHARE NOWAIT").find_by!(id: order.patient_id, user_id: order.user_id)
        { attempt_no: attempt, version: order.lock_version,
          arrival: order.fulfillment.slice("state", "arrived_at", "report_at", "late_minutes", "blocked"),
          correction: (order.fulfillment.dig("checkin_review", "note") if order.fulfillment["state"] == "rejected"),
          service: order.item["name"], start_at: order.scheduled_at,
          area: order.location["area"], hospital: order.location["hospital"], patient: order.snapshot.dig("patient", "name"),
          contact: order.current_contact.slice("name", "phone"),
          remark: order.latest_contact_change&.fetch("remark")&.presence,
          address: (order.details["address"] if order.location["type"] == "home") }.compact
      end
    rescue ActiveRecord::RecordNotFound, ActiveRecord::LockWaitTimeout
      raise Patients::Denied
    end

    def self.current_worker?(identity, person) = MiniProgramRole.current_worker?(identity, person)

    def self.estimate(order)
      terms = order.checkout["commission"]
      return unless terms
      fixed = terms["mode"] == "fixed"
      cents = if fixed
        terms["fixed_cents"]
      elsif terms["rate_bps"].is_a?(Integer) && terms["rate_bps"].between?(0, 10000)
        Rational(order.item.fetch("price") * terms["rate_bps"], 10_000).round
      end
      return unless cents
      { cents: cents, mode: fixed ? "fixed" : "rate", rate_bps: (terms["rate_bps"] unless fixed),
        settle_days: terms["settle_days"] }.compact
    end
    private_class_method :current_worker?
  end
end
