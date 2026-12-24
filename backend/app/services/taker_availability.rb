# An advisory read. A booking writer must lock the person and reload all facts
# (including holds, invitations, actual service and leave) before committing.
class TakerAvailability
  Result = Data.define(:earliest, :latest, :ranges, :reasons, :duration)

  def self.for_day(taker:, service:, date:, buyer_id: nil, now: Time.current, orders: nil, area_id: nil,
                   hospital_id: nil, selected_skill_ids: [], exclude_order_id: nil, patient_id: nil)
    taker = Taker.live.find(taker.id)
    service = Service.find(service.id)
    earliest = now + service.rules.fetch("advance_booking", 0).minutes
    midnight = date.in_time_zone
    first = [ midnight, earliest ].max
    raise Catalog::Error, "当天已不满足最少提前时间" if first >= midnight.tomorrow

    area, hospital, days = ServiceBooking.conditions!(service: service, at: first, now: now, area_id: area_id,
      hospital_id: hospital_id, selected_skill_ids: selected_skill_ids, redemption: false)
    orders ||= Appointments::Calendar.for_booking(taker_ids: [ taker.id ], except: exclude_order_id, patient_id: patient_id)
    checker = new(taker: taker, service: service, buyer_id: buyer_id, now: now, orders: orders,
      area_id: area.id, hospital_id: hospital&.id, selected: selected_skill_ids,
      exclude_order_id: exclude_order_id, patient_id: patient_id)
    latest = now.in_time_zone.to_date + days
    checker.day(midnight, earliest, latest)
  end

  def initialize(taker:, service:, area_id:, hospital_id: nil, selected: [], buyer_id: nil, now: Time.current,
                 orders: [], exclude_order_id: nil, patient_id: nil, extra_minutes: 0)
    @service, @duration = service, service.duration + extra_minutes
    @groups, @selected = service.requirements, selected
    skills = taker.taker_skills
    skills = skills.preload(:skill, :proofs_attachments) unless skills.loaded?
    @eligibility = TakerEligibility.new(taker, items: skills, account: taker.user, at: now)
    @issues = @eligibility.identity_issues(buyer_id: buyer_id)
    @issues.concat(@eligibility.restrictions(service, groups: @groups, selected: selected))
    if @issues.delete("未满足指定能力")
      missing = selected - @eligibility.effective_ids
      @issues << "未满足指定能力（#{Skill.where(id: missing).order(:id).pluck(:name).join("、")}）"
    end
    area = Area.find_by(id: area_id)
    @issues << "地点超出服务范围" unless area && Taker.covering(area).exists?(taker.id)
    @calendar = TakerSchedule.new(taker.schedule)
    @busy = TakerCommitments.new(taker, settings: Directory.booking.settings, campus: hospital_id,
      orders: orders, exclude_order_id: exclude_order_id, patient_id: patient_id, presence: service.rules["requires_presence"])
  end

  def unavailable_reason(at) = @issues.first || (at && conflict(at.in_time_zone))

  def check!(at)
    reason = unavailable_reason(at)
    raise Catalog::Error, reason if reason

    true
  end

  # Each range describes inclusive start minutes, not the end of a shift.
  def day(midnight, earliest, latest)
    ranges = []
    reasons = @issues.dup
    if reasons.empty?
      minute = [ ((earliest - midnight) / 60).ceil, 0 ].max
      while minute < 1440
        reason = conflict(midnight + minute * 60)
        if reason
          reasons << reason unless reasons.include?(reason)
        elsif ranges.last && ranges.last.last == minute - 1
          ranges.last[1] = minute
        else
          ranges << [ minute, minute ]
        end
        minute += 1
      end
      reasons << "当天已不满足最少提前时间" if reasons.empty? && ranges.empty?
    end
    Result.new(earliest, latest, ranges, reasons, @duration)
  end

  private

  def conflict(at)
    finish = at + @duration * 60
    if @eligibility.restrictions(@service, groups: @groups, selected: @selected, finish: finish).any?
      return "技能或资质有效期不能覆盖全程"
    end

    @calendar.conflict(at, finish, @service.id) || @busy.conflict(at, finish)
  end
end
