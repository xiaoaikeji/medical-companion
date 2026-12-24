module Appointments
  class CoordinatedCheckout
    def initialize(session)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      @session = session
    end

    def options(id, version:)
      process(id, version, selection: :options)
    end

    def preview(id, version:, **choice)
      process(id, version, selection: Pricing.select(**choice))
    end

    def confirm!(id, version:, ticket:)
      raise Pricing::Changed, "请先核对本次报价" unless ticket.is_a?(String) && ticket.present?
      process(id, version, ticket: ticket)
    end

    private

    def process(id, version, selection: nil, ticket: nil)
      @session.transaction do |user, _|
        original = Order.where(user: user).find(id)
        patient = Patient.active.lock.find_by!(user: user, id: original.patient_id)
        order = Order.lock.find_by!(user: user, patient: patient, id: original.id)
        if ticket && order.checkout && order.checkout["fingerprint"] == Checkout.fingerprint(ticket)
          next order
        end
        plan = order.coordination
        unless Coordination.open?(order) && plan["state"] == "agreed" && order.lock_version == version
          raise Coordination::Stale, "安排已变化，请先在原单确认最新方案"
        end

        context = [ "coordination", order.id, version, patient.lock_version ]
        selection ||= Pricing.decode(ticket, user, context)
        at = Time.zone.iso8601(plan.fetch("start_at"))
        person_id = Directory.id(plan["taker_id"])
        raise Coordination::Stale unless person_id
        Pricing.lock_rules!
        Intake.verify_mobile!(user)
        match = Matching.for_order(order, at, requested: person_id, exclusive: ticket.present?,
          redemption: selection == :options || selection.card?)
        unless match.people.first.user_id == plan.fetch("taker_user_id")
          raise Coordination::Stale, "服务人员已变化，请重新安排"
        end
        unless match.duplicates.map(&:stringify_keys) == plan.fetch("confirmed_duplicates", [])
          raise Matching::Conflict, "存在新的重叠预约，请查看原单后重新选择安排"
        end
        pricing = Pricing.new(user, order.service, order.item.fetch("price"), at, context, worker: match.people.first)
        next pricing.options if selection == :options
        quote = pricing.quote(selection, expected: ticket)
        next quote unless ticket

        data = order.details.deep_dup
        data.fetch("assignment").fetch("coordination")["state"] = "checkout"
        checkout = Checkout.new(quote, at, person_id)
        order.update!(checkout.attributes(data, order.item.fetch("duration")))
        checkout.reserve!(order)
        Log.record!(source: "user", actor: user, target: order, category: "appointment", action: "appointment.checkout",
          details: { order_no: order.order_no, before: "agreed", after: "checkout", taker_id: person_id,
            start_at: at.iso8601, payable: order.payable, version: order.lock_version })
        order
      end
    end
  end
end
