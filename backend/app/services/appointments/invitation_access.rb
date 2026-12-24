module Appointments
  # A verified login alone is not proof of the currently selected worker
  # identity. The mini-program identity switch has not been connected yet.
  class InvitationAccess
    def self.read(session, id:, attempt:)
      raise Patients::Denied unless session.is_a?(Patients::Session)

      session.transaction do |user, identity|
        order = Order.lock("FOR SHARE NOWAIT").find(id)
        unless Dispatch.settled?(order) && order.active_invitation?(attempt) &&
            user.id == order.assignment["taker_user_id"] && user.id != order.user_id
          raise Patients::Denied
        end
        person = Taker.live.lock("FOR SHARE NOWAIT").find_by!(id: order.taker_id, user_id: user.id, status: 1)
        raise Patients::Denied unless current_worker?(identity, person)

        first = order.snapshot.dig("patient", "name").to_s.first
        { attempt_no: attempt, deadline: order.invitation_due, service: order.item["name"],
          start_at: order.scheduled_at, area: order.location["area"],
          hospital: (order.location["hospital"] if order.hospital_id),
          patient: first&.match?(/\p{L}/) ? "#{first}＊＊" : "＊＊", commission: estimate(order) }.compact
      end
    rescue ActiveRecord::RecordNotFound, ActiveRecord::LockWaitTimeout
      raise Patients::Denied
    end

    def self.current_worker?(_identity, _person) = false

    def self.estimate(order)
      terms = order.checkout["commission"]
      return unless terms
      fixed = terms["mode"] == "fixed"
      cents = if fixed
        terms["fixed_cents"]
      elsif terms["rate_bps"]
        Rational(order.item.fetch("price") * terms["rate_bps"], 10_000).round
      end
      return unless cents
      { cents: cents, mode: fixed ? "fixed" : "rate", rate_bps: (terms["rate_bps"] unless fixed),
        settle_days: terms["settle_days"] }.compact
    end
    private_class_method :current_worker?, :estimate
  end
end
