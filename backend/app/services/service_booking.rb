class ServiceBooking
  class Unavailable < Catalog::Error; end

  # A server-verified slot can carry the staffing checks. Back-office estimates
  # without a specific attendant are never evidence of staff availability.
  def self.conditions!(service:, at:, now:, hospital_id:, area_id:, redemption:, selected_skill_ids:,
                       manual_hospital: nil, time_pending: false, dispatch_order: nil)
    begin
      service.bookable!(redemption: redemption)
    rescue Catalog::Error => error
      raise Unavailable, error.message
    end
    settings = Directory.booking.settings
    days = settings["max_days"]
    raise Catalog::Error, "请先在预约设置发布最远可约天数" unless days.is_a?(Integer) && days.positive?
    # The booking window governs choosing a time, not staffing an already settled slot.
    if dispatch_order
      unless dispatch_order.is_a?(Order) && dispatch_order.persisted? && !dispatch_order.changed? &&
          Appointments::Materials.open?(dispatch_order) && dispatch_order.service_id == service.id &&
          dispatch_order.scheduled_at && dispatch_order.scheduled_at == at && at > now
        raise Unavailable, "请重新核实原单及预约时间"
      end
    elsif !(time_pending && at.nil? && service.location_type == "hospital")
      earliest = now + service.rules.fetch("advance_booking", 0).minutes
      raise Unavailable, "预约时间过早，请重新选择" unless at.respond_to?(:in_time_zone) && at >= earliest
      raise Unavailable, "超过最远可约日期" if at.in_time_zone.to_date > now.in_time_zone.to_date + days
    end

    if manual_hospital.present?
      area = Area.find_by(id: Directory.id(area_id))
      unless service.location_type == "hospital" && hospital_id.nil? && area&.covered_by
        raise Unavailable, "请核对手填医院和服务地区"
      end
    elsif service.location_type == "hospital"
      hospital = Hospital.find_by(id: Directory.id(hospital_id))
      raise Unavailable, "请选择有效院区" unless hospital
      reason = hospital.unavailable_reason(settings["hospital_enabled"] == true)
      raise Unavailable, reason if reason
      area = hospital.area
      raise Unavailable, "院区不属于所选地区" if area_id.present? && area.lineage.none? { |a| a.id == Directory.id(area_id) }
    else
      area = Area.find_by(id: Directory.id(area_id))
      raise Unavailable, "请填写开放地区内的上门地址" unless area&.covered_by
    end
    groups = service.requirements
    unless selected_skill_ids.is_a?(Array) && (selected_skill_ids - groups.flatten).empty? &&
        Skill.where(enabled: true, id: selected_skill_ids).count == selected_skill_ids.size
      raise Unavailable, "请重新核对指定的技能和资质"
    end
    [ area, hospital, days, groups ]
  end

  def self.check!(service:, at:, hospital_id: nil, area_id: nil, address: nil, redemption: false,
                  now: Time.current, staff: nil, overtime_units: 0, selected_skill_ids: [],
                  manual_hospital: nil, time_pending: false, dispatch_order: nil)
    area, hospital, days, groups = conditions!(service: service, at: at, now: now, hospital_id: hospital_id,
      area_id: area_id, redemption: redemption, selected_skill_ids: selected_skill_ids,
      manual_hospital: manual_hospital, time_pending: time_pending && !staff, dispatch_order: dispatch_order)
    if service.location_type == "home" && address.blank?
      raise Catalog::Error, "请填写开放地区内的上门地址"
    end
    overtime = service.rules["overtime"]
    unless overtime_units.is_a?(Integer) && (overtime_units.zero? || (overtime_units.positive? && overtime))
      raise Catalog::Error, "请选择有效加时单位"
    end
    extra_minutes = overtime_units * overtime.to_h["unit_minutes"].to_i
    if staff.is_a?(Hash) && staff.key?(:taker_id)
      taker = Taker.live.lock("FOR SHARE").find_by(id: Directory.id(staff[:taker_id]))
      raise Catalog::Error, "请核对人员和下单账号" unless taker && Directory.id(staff[:buyer_id])

      raise Catalog::Error, "请核对已有预约" unless staff[:orders].is_a?(Array)
      TakerAvailability.new(taker: taker, service: service, area_id: area.id, hospital_id: hospital&.id,
        selected: selected_skill_ids, now: now, extra_minutes: extra_minutes, buyer_id: staff[:buyer_id],
        orders: staff.fetch(:orders), patient_id: staff[:patient_id], exclude_order_id: staff[:exclude_order_id]).check!(at)
    elsif staff
      check_staff!(service, staff, selected_skill_ids, at, extra_minutes)
    end
    { "name" => service.name, "code" => service.code, "version" => service.lock_version,
      "base_price" => service.price, "price" => service.price, "price_source" => "platform", "duration" => service.duration,
      "notice" => service.details["notice"], "details" => service.details, "conditions" => service.rules,
      "area_id" => area.id, "hospital_id" => hospital&.id, "at" => at&.iso8601(6), "max_days" => days,
      "overtime" => overtime, "extra_cents" => overtime_units * overtime.to_h["unit_cents"].to_i,
      "skill_requirements" => groups, "selected_skill_ids" => selected_skill_ids }
  end

  def self.check_staff!(service, staff, selected_skill_ids, at, extra_minutes, duration: service.duration)
    raise Catalog::Error, "请重新核对本次服务人员" unless staff.is_a?(Hash)

    groups = service.requirements
    finish = at + (duration + extra_minutes).minutes
    if staff.key?(:taker_id)
      taker = Taker.live.lock("FOR SHARE").find_by(id: Directory.id(staff[:taker_id]))
      raise Catalog::Error, "请核对人员和下单账号" unless taker && Directory.id(staff[:buyer_id])

      eligibility = TakerEligibility.new(taker, items: taker.taker_skills.preload(:skill, :proofs_attachments),
        account: taker.user, at: at)
      issues = eligibility.identity_issues(buyer_id: staff[:buyer_id], accepted: true)
      issues.concat(eligibility.restrictions(service, groups: groups, selected: selected_skill_ids, finish: finish, accepted: true))
      raise Catalog::Error, issues.join("、") if issues.any?
      return true
    end

    valid = Skill.where(id: Array(staff[:skill_ids]), enabled: true).select do |skill|
      expiry = staff.fetch(:expires, {})[skill.id]
      expiry ? expiry >= finish : !skill.rules["expiry_required"]
    end.map(&:id)
    # Only legacy trusted estimates use immutable codes. Personnel records use IDs.
    issues = TakerEligibility.conditions(service, groups, selected_skill_ids, valid,
      approved: Array(staff[:approved]).include?(service.code), blocked: Array(staff[:blocked]).include?(service.code),
      excluded: Array(staff[:excluded]).include?(service.code))
    raise Catalog::Error, "请重新核对人员资质和完整排班" unless issues.empty? && staff[:available] == true
  end
end
