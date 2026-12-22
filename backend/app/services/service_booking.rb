class ServiceBooking
  # A server-verified slot can carry the staffing checks. Back-office estimates
  # without a specific attendant are never evidence of staff availability.
  def self.check!(service:, at:, hospital_id: nil, area_id: nil, address: nil, redemption: false,
                  now: Time.current, staff: nil, overtime_units: 0, selected_skill_ids: [])
    service.bookable!(redemption: redemption)
    settings = Directory.booking.settings
    days = settings["max_days"]
    raise Catalog::Error, "请先在预约设置发布最远可约天数" unless days.is_a?(Integer) && days.positive?
    earliest = now + service.rules.fetch("advance_booking", 0).minutes
    raise Catalog::Error, "预约时间过早，请重新选择" unless at.respond_to?(:in_time_zone) && at >= earliest
    raise Catalog::Error, "超过最远可约日期" if at.in_time_zone.to_date > now.in_time_zone.to_date + days

    if service.location_type == "hospital"
      hospital = Hospital.find_by(id: Directory.id(hospital_id))
      raise Catalog::Error, "请选择有效院区" unless hospital
      reason = hospital.unavailable_reason(settings["hospital_enabled"] == true)
      raise Catalog::Error, reason if reason
      area = hospital.area
      raise Catalog::Error, "院区不属于所选地区" if area_id.present? && area.lineage.none? { |a| a.id == Directory.id(area_id) }
    else
      area = Area.find_by(id: Directory.id(area_id))
      raise Catalog::Error, "请填写开放地区内的上门地址" unless area&.covered_by && address.present?
    end
    groups = service.requirements
    unless selected_skill_ids.is_a?(Array) && (selected_skill_ids - groups.flatten).empty? &&
        Skill.where(enabled: true, id: selected_skill_ids).count == selected_skill_ids.size
      raise Catalog::Error, "请重新核对指定的技能和资质"
    end
    overtime = service.rules["overtime"]
    unless overtime_units.is_a?(Integer) && (overtime_units.zero? || (overtime_units.positive? && overtime))
      raise Catalog::Error, "请选择有效加时单位"
    end
    extra_minutes = overtime_units * overtime.to_h["unit_minutes"].to_i
    check_staff!(service, staff, selected_skill_ids, at, extra_minutes) if staff
    { "name" => service.name, "code" => service.code, "version" => service.lock_version,
      "base_price" => service.price, "price" => service.price, "price_source" => "platform", "duration" => service.duration,
      "notice" => service.details["notice"], "details" => service.details, "conditions" => service.rules,
      "area_id" => area.id, "hospital_id" => hospital&.id, "at" => at.iso8601(6), "max_days" => days,
      "overtime" => overtime, "extra_cents" => overtime_units * overtime.to_h["unit_cents"].to_i,
      "skill_requirements" => groups, "selected_skill_ids" => selected_skill_ids }
  end

  def self.check_staff!(service, staff, selected_skill_ids, at, extra_minutes)
    raise Catalog::Error, "请重新核对本次服务人员" unless staff.is_a?(Hash)

    groups = service.requirements
    finish = at + (service.duration + extra_minutes).minutes
    valid = Skill.where(id: Array(staff[:skill_ids]), enabled: true).select do |skill|
      expiry = staff.fetch(:expires, {})[skill.id]
      expiry ? expiry >= finish : !skill.rules["expiry_required"]
    end.map(&:id)
    qualified = groups.all? { |group| group.intersect?(valid) } && (selected_skill_ids - valid).empty?
    approved = !service.rules["manual_approval_required"] || Array(staff[:approved]).include?(service.code)
    raise Catalog::Error, "请重新核对人员资质和完整排班" unless qualified && approved && staff[:available] == true &&
      !Array(staff[:blocked]).include?(service.code) && !Array(staff[:excluded]).include?(service.code)
  end
end
