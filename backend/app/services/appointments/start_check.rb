module Appointments
  # Authorization and material checks apply equally to verification and
  # assistance. Never use a caller-supplied calendar or a cached ready label.
  class StartCheck
    class PassReview < Catalog::Error; end

    def initialize(order, person)
      @order, @person = order, person
    end

    def call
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
      unless service.code == @order.item["code"] && service.duration == @order.item["duration"] &&
          service.location_type == @order.location["type"] && service.rules["requires_presence"] == @order.snapshot["requires_presence"] &&
          location && Taker.covering(area).exists?(@person.id)
        raise Catalog::Error, "请核实原单项目、地点和服务范围"
      end
      verify_materials!
      calendar = Calendar.for(taker_ids: [ @person.id ], patient_id: @order.patient_id, except: @order.id)
      busy = TakerCommitments.new(@person, settings: Directory.booking.settings, campus: @order.hospital_id,
        orders: calendar, patient_id: @order.patient_id, presence: @order.snapshot["requires_presence"])
      now, entry = settlement!
      finish = now + service.duration.minutes
      ServiceBooking.check_staff!(service, { taker_id: @person.id, buyer_id: @order.user_id }, selected, now, 0)
      conflict = busy.conflict(now, finish) || TakerSchedule.new(@person.schedule).conflict(now, finish, service.id)
      raise Matching::Conflict, "#{conflict}，请客服核实，原安排未变" if conflict

      [ now, finish, entry ]
    end

    private

    def settlement!
      Settlement.new(@order).verify_settled!
      now = Time.current.floor(6)
      [ now, Redemption.start_entry!(@order, now) ]
    rescue Catalog::Error => error
      raise unless @order.checkout["choice"] == "card"
      raise PassReview, error.message
    end

    def verify_materials!
      data = Materials.current(@order)
      patient = @order.patient
      unless data && @order.status == "scheduled" &&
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
