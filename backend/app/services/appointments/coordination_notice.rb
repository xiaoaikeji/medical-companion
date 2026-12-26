module Appointments
  # Delivery is only a reminder. Only Coordination.receive! can start the
  # buyer's reply window. The same check also runs on read-only task pages.
  class CoordinationNotice
    EVENT = "appointment.proposed"

    def self.current?(order, event)
      return false unless Coordination.open?(order) && !order.supplement? && event.action == EVENT &&
        event.target_type == "Order" && event.target_id == order.id && event.category == "appointment" &&
        event.source == "admin" && event.status == "success" && event.details["order_no"] == order.order_no

      plan = order.coordination
      minutes = plan["reply_minutes"]
      return false unless plan["state"] == "proposed" && plan["notified_at"].nil? && plan["reply_due_at"].nil? &&
        minutes.is_a?(Integer) && minutes.positive? && Directory.booking.settings["reply_minutes"] == minutes &&
        event.details["version"] == order.lock_version && event.details["after"] == "proposed" &&
        event.details.values_at("taker_id", "start_at") == plan.values_at("taker_id", "start_at")

      at = Time.zone.iso8601(plan.fetch("start_at"))
      return false unless at.future? && Patient.active.exists?(id: order.patient_id, user_id: order.user_id)

      taker = Taker.live.find_by(id: plan.fetch("taker_id"), user_id: plan.fetch("taker_user_id"), status: 1)
      taker.present? && available?(order, taker, at)
    rescue Catalog::Error, ActiveRecord::RecordNotFound, KeyError, ArgumentError, TypeError
      false
    end

    # Use the existing advisory checks. Calling Matching.for_order here
    # would acquire booking and personnel locks during a desk lookup.
    def self.available?(order, taker, at)
      service = Service.find(order.service_id)
      return false unless service.duration == order.item["duration"] && service.location_type == order.location["type"] &&
        service.rules["requires_presence"] == order.snapshot["requires_presence"]

      selected = order.snapshot.fetch("selected_skill_ids")
      terms = ServiceBooking.check!(service: service, at: at, area_id: order.area_id, hospital_id: order.hospital_id,
        selected_skill_ids: selected, address: order.details["address"], manual_hospital: order.details["hospital_name"])
      orders = Calendar.for_booking(taker_ids: [ taker.id ], patient_id: order.patient_id, except: order.id)
      TakerAvailability.new(taker: taker, service: service, area_id: terms.fetch("area_id"), hospital_id: order.hospital_id,
        selected: selected, buyer_id: order.user_id, patient_id: order.patient_id, orders: orders).unavailable_reason(at).nil?
    end
    private_class_method :available?
  end
end
