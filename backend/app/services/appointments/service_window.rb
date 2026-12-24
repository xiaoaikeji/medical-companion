module Appointments
  # Use the purchased duration, but recheck current requirements, credentials,
  # authorizations and the actual calendars under the original locks.
  class ServiceWindow
    def initialize(order, person)
      @order, @person = order, person
    end

    def check!(extra_minutes: nil)
      Pricing.lock_rules!
      service = Service.lock("FOR SHARE").find(@order.service_id)
      selected = @order.snapshot.fetch("selected_skill_ids")
      Skill.where(id: service.requirements.flatten | selected).order(:id).lock("FOR SHARE").load
      service.bookable!(redemption: true)
      area = Area.lock("FOR SHARE").find(@order.area_id)
      hospital = Hospital.lock("FOR SHARE").find(@order.hospital_id) if @order.hospital_id
      location = if service.location_type == "home"
        !hospital && @order.details["address"].present?
      elsif hospital
        hospital.area_id == area.id && !hospital.deleted_at && hospital.enabled?
      else
        @order.details["hospital_name"].present?
      end
      unless service.code == @order.item["code"] && (extra_minutes || service.duration == @order.item["duration"]) &&
          service.location_type == @order.location["type"] && service.rules["requires_presence"] == @order.snapshot["requires_presence"] &&
          location && Taker.covering(area).exists?(@person.id)
        raise Catalog::Error, "请核实原单项目、地点和服务范围"
      end
      verify_materials!
      calendar = Calendar.for_booking(taker_ids: [ @person.id ], patient_id: @order.patient_id, except: @order.id)
      busy = TakerCommitments.new(@person, settings: Directory.booking.settings, campus: @order.hospital_id,
        orders: calendar, patient_id: @order.patient_id, presence: @order.snapshot["requires_presence"])
      now = extra_minutes ? Time.zone.iso8601(@order.fulfillment.fetch("started_at")) : yield
      duration = @order.item.fetch("duration")
      finish = now + (duration + extra_minutes.to_i).minutes
      ServiceBooking.check_staff!(service, { taker_id: @person.id, buyer_id: @order.user_id }, selected, now, extra_minutes.to_i, duration: duration)
      conflict = busy.conflict(now, finish) || TakerSchedule.new(@person.schedule).conflict(now, finish, service.id)
      raise Matching::Conflict, "#{conflict}，请客服核实，原安排未变" if conflict

      [ now, finish ]
    end

    private

    def verify_materials!
      data = Materials.current(@order)
      patient = @order.patient
      unless data && @order.status.in?(%w[scheduled in_service]) &&
          Patients::OrderAccess.types?(data["required_documents"]) && Patients::OrderAccess.types?(data["view_documents"]) &&
          Patients::OrderAccess.types?(data["authorized_documents"]) && data["revisions"].is_a?(Hash) &&
          (data["view_documents"] - data["required_documents"]).empty? &&
          data["required_documents"].all? { |type| patient.public_send(Patient::DOCUMENTS.fetch(type)).present? } &&
          (data["view_documents"] - Patients::OrderAccess.authorized(PatientOrders.facts(@order), patient)).empty?
        raise Catalog::Error, "请核对本单材料，由下单人补齐并逐项授权"
      end
    end
  end
end
