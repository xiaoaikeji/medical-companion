module Appointments
  class Matching
    Result = Data.define(:terms, :area, :campus, :people, :duplicates)
    class Conflict < Catalog::Error; end

    def self.for_order(order, at, requested: nil, exclusive: false, redemption: false, explain: false, dispatch: false)
      service = Service.lock("FOR SHARE").find(order.service_id)
      unless service.duration == order.item["duration"] && service.location_type == order.location["type"] &&
          service.rules["requires_presence"] == order.snapshot["requires_presence"]
        raise Conflict, "服务内容已变化，请重新核实"
      end
      new(buyer_id: order.user_id, patient_id: order.patient_id, service: service, except: order.id).call(
        at: at, area_id: order.area_id, hospital_id: order.hospital_id, address: order.details["address"],
        manual: order.details["hospital_name"], selected: order.snapshot.fetch("selected_skill_ids"), requested: requested,
        exclusive: exclusive, redemption: redemption, explain: explain, dispatch_order: (order if dispatch))
    end

    def initialize(buyer_id:, patient_id:, service:, except: nil)
      @buyer_id, @patient_id, @service, @except = buyer_id, patient_id, service, except
    end

    def call(at:, area_id:, hospital_id:, address:, manual:, selected:, requested: nil, exclusive: false,
             redemption: false, explain: false, dispatch_order: nil)
      Setting.lock("FOR SHARE").find_by!(key: "booking")
      campus = Hospital.lock("FOR SHARE").find(hospital_id) if hospital_id
      area = Area.lock("FOR SHARE").find(campus&.area_id || area_id)
      Area.where(id: area.lineage.map(&:id)).order(:id).lock("FOR SHARE").load
      Skill.where(id: @service.requirements.flatten).order(:id).lock("FOR SHARE").load
      scope = Taker.covering(area).where(status: 1).where.not(user_id: @buyer_id)
      scope = scope.where(id: requested) if requested
      people = if at || requested
        scope.order(:id).lock(exclusive && requested ? "FOR UPDATE" : "FOR SHARE").preload(taker_skills: [ :skill, :proofs_attachments ]).to_a
      else
        []
      end
      # A worker can also be a buyer. Never wait on an inverted account lock.
      accounts = User.where(id: people.map(&:user_id)).order(:id).lock("FOR SHARE NOWAIT").index_by(&:id)
      people.each { |worker| worker.user = accounts[worker.user_id] }
      facts = Calendar.for_booking(taker_ids: people.map(&:id), patient_id: @patient_id, except: @except)
      terms = ServiceBooking.check!(service: @service, at: at, area_id: area_id, hospital_id: hospital_id,
        address: address, selected_skill_ids: selected, manual_hospital: manual, redemption: redemption,
        time_pending: at.nil?, dispatch_order: dispatch_order)
      duplicates = at ? overlaps(facts, at) : []
      calendars = facts.group_by { |fact| fact[:taker_id] }
      reason = nil
      people.select! do |worker|
        check = TakerAvailability.new(taker: worker, service: @service, area_id: area.id, hospital_id: hospital_id,
          selected: selected, buyer_id: @buyer_id, orders: calendars.fetch(worker.id, []))
        reason = check.unavailable_reason(at)
        reason.nil?
      end
      if requested && people.empty?
        if explain
          raise Conflict, "原指定人员不可约（#{reason || '请核实接单状态和服务地区，下单人不能接自己的单'}），请与下单人重新核对"
        end
        raise Conflict, "指定的服务人员不可约，请换人或改期"
      end
      Result.new(terms, area, campus, people, duplicates)
    rescue ActiveRecord::RecordNotFound
      raise Catalog::Error, "请核对预约设置、项目和地区"
    rescue ActiveRecord::LockWaitTimeout
      raise Catalog::Error, "预约信息正在更新，请稍后重试"
    end

    private

    def overlaps(facts, at)
      finish = at + @service.duration.minutes
      facts.filter_map do |fact|
        next unless fact[:patient_id] == @patient_id && fact[:start_at]
        next unless at < TakerCommitments.finish_of(fact) && finish > TakerCommitments.start_of(fact)
        if fact[:requires_presence] && @service.rules["requires_presence"]
          raise Conflict, "服务对象须同时到场，请先调整预约时间"
        end
        fact.slice(:order_id, :number, :version) if fact[:service_id] == @service.id
      end
    end
  end
end
