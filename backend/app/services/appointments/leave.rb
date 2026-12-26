module Appointments
  # One request blocks new work immediately. Existing promises are reviewed
  # individually, against their original round and the current order version.
  class Leave
    ACTIONS = { "taker.leave_requested" => "提交请假", "taker.leave_withdrawn" => "撤销请假",
      "taker.leave_approved" => "通过请假", "taker.leave_rejected" => "驳回请假", "taker.leave_item" => "核对请假关联单" }.freeze
    STATES = { "pending" => "待审核", "approved" => "已通过", "rejected" => "已驳回", "withdrawn" => "已撤销", "ended" => "已结束" }.freeze
    OPERATIONS = { "withdraw" => "撤回邀请", "approve" => "同意退出", "reject" => "驳回退出",
      "handover" => "登记人工交接", "checked" => "已另行处理", "keep" => "核对并保留原约" }.freeze
    KINDS = { "invited" => "待接邀请", "accepted" => "已接未开始", "serving" => "服务中",
      "held" => "原单已保留时段", "payment_unknown" => "待核实付款" }.freeze

    def self.permitted?(access) = access.coordinate_orders? && access.global?

    def self.worker(session)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |user, identity|
        person = Taker.live.lock.find_by!(user_id: user.id, status: [ 1, 4 ])
        raise Patients::Denied unless InvitationAccess.verified?(identity, person)
        yield person, user
      end
    rescue ActiveRecord::RecordNotFound
      raise Patients::Denied
    rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      raise Catalog::Error, "预约正在变更，请重新核对"
    end

    def self.preview(session, start_at:, end_at:)
      worker(session) do |person, _|
        overlaps(person, start_at, end_at).map { |item| item.slice("at", "kind") }
      end
    end

    def self.mine(session)
      worker(session) do |person, user|
        person.schedule.fetch("leaves", []).filter_map do |row|
          next unless row["user_id"] == user.id
          decision = row["history"].reverse.find { |item| item["action"].in?(%w[approved rejected]) }
          row.slice("no", "start_at", "end_at", "reason", "version").merge("status" => status(row),
            "opinion" => decision&.fetch("note", nil), "pending_orders" => row["items"].count { |item| !item["result"] })
        end
      end
    end

    def self.file!(session, key:, start_at:, end_at:, reason:)
      worker(session) do |person, user|
        raise Catalog::Error, "请重新提交请假" unless key.is_a?(String) && key.strip.present? && key.size <= 100
        request = Digest::SHA256.hexdigest([ user.id, key ].to_json)
        note = Change.note(reason)
        rows = person.schedule.fetch("leaves", [])
        if (old = rows.find { |r| r["request"] == request })
          unless [ start_at, end_at ] == times(old) && old["reason"] == note
            raise Catalog::Error, "请假已提交，请勿重复修改"
          end
          next old["no"]
        end
        items = overlaps(person, start_at, end_at)
        if rows.any? { |r| active?(r) && times(r).first < end_at && times(r).last > start_at }
          raise Catalog::Error, "该时段已有请假申请"
        end
        no = BusinessNumber.generate(Time.current)
        raise Catalog::Error, "请重新提交请假" if rows.any? { |r| r["no"] == no }
        data = { "no" => no, "start_at" => start_at.iso8601(6), "end_at" => end_at.iso8601(6), "reason" => note,
          "request" => request, "user_id" => user.id, "status" => "pending", "version" => 0, "items" => items }
        new(person, data).save!(user, "requested")
        no
      end
    end

    def self.withdraw!(session, no:, version:)
      worker(session) do |person, user|
        leave = find(person, no, version)
        raise Patients::Denied unless leave.data["user_id"] == user.id
        leave.finish!(user, "withdrawn")
      end
    end

    def self.review!(admin, person_id:, no:, version:, operation:, note:, order_id: nil, order_version: nil)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        raise Patients::Denied unless permitted?(Admins::UserAccess.new(actor))
        changes_order = order_id && operation.in?(%w[withdraw approve reject handover])
        if changes_order
          # Match Dispatch.staff and Change.staff before taking the order and taker locks.
          # Only locate the keys here. Recheck ownership on the locked row.
          scope = scope.appointments
          keys = scope.select(:user_id, :patient_id).find(order_id)
          User.lock("FOR UPDATE NOWAIT").find(keys.user_id)
          Patient.lock("FOR UPDATE NOWAIT").find_by!(id: keys.patient_id, user_id: keys.user_id)
          scope = scope.where(user_id: keys.user_id, patient_id: keys.patient_id)
        end
        row = scope.lock("FOR UPDATE NOWAIT").find(order_id) if order_id
        person = Taker.lock(changes_order ? "FOR UPDATE NOWAIT" : true).find(person_id)
        leave = find(person, no, version)
        if row
          raise Catalog::Error, "订单已变化，请重新核对" unless row.lock_version == order_version
          leave.process!(actor, row, operation, Change.note(note))
        else
          raise Catalog::Error, "请选择审核意见" unless operation.in?(%w[approved rejected])
          leave.finish!(actor, operation, Change.note(note))
        end
      end
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      raise Catalog::Error, "订单或人员安排已变化，请重新核对"
    end

    def self.times(data) = %w[start_at end_at].map { |key| Time.zone.iso8601(data.fetch(key)) }

    def self.status(data)
      return "ended" if data["status"].in?(%w[pending approved]) && times(data).last <= Time.current
      data["status"]
    end

    def self.active?(data) = status(data).in?(%w[pending approved])

    def self.options(data, item, order, person_id)
      return [] if item["result"]
      if item["attempt"] != order.assignment["attempt_no"] || order.scheduled_at&.iso8601 != item["at"] ||
          !order.status.in?(%w[pending_payment pending_confirmation scheduled in_service]) ||
          (order.taker_id != person_id && order.assignment.dig("hold", "status") != "held")
        return [ "checked" ]
      end
      return [ "keep" ] unless active?(data)
      return [ "handover" ] if Change.handover?(order)
      return [] unless Change.actionable?(order)
      return [ "withdraw" ] if order.active_invitation?(item["attempt"])
      return %w[approve reject] if PatientOrders.facts(order).eligible
      []
    end

    def self.find(person, no, version)
      data = person.schedule.fetch("leaves", []).find { |r| r["no"] == no }
      raise ActiveRecord::RecordNotFound unless data
      raise Catalog::Error, "申请已变化，请刷新后核对" unless version == data["version"]
      new(person, data.deep_dup)
    end

    def self.overlaps(person, start_at, end_at)
      unless [ start_at, end_at ].all? { |at| at.is_a?(Time) } && start_at < end_at && end_at > Time.current
        raise Catalog::Error, "请核对请假起止时间"
      end
      facts = Calendar.for(taker_ids: [ person.id ]).select do |fact|
        fact[:taker_id] == person.id && TakerCommitments.start_of(fact) < end_at && TakerCommitments.finish_of(fact) > start_at
      end
      orders = Order.where(id: facts.pluck(:order_id)).order(:id).lock("FOR SHARE NOWAIT").index_by(&:id)
      facts.map do |fact|
        row = orders.fetch(fact[:order_id])
        raise Catalog::Error, "安排已变化，请重新核对" unless row.lock_version == fact[:version]
        { "id" => row.id, "attempt" => row.assignment["attempt_no"], "at" => row.scheduled_at.iso8601, "kind" => fact[:state].to_s }
      end
    end
    private_class_method :worker, :find, :overlaps, :new

    attr_reader :data
    def initialize(person, data)
      @person, @data = person, data
    end

    def number = data["no"]

    def affects?(row)
      item = data["items"].find { |i| i["id"] == row.id }
      locked = Taker.lock.find(@person.id).schedule.fetch("leaves", []).find { |r| r["no"] == number }
      item && locked == data && row.taker_id == @person.id && Leave.active?(data) && !item["result"] &&
        row.assignment["attempt_no"] == item["attempt"] && row.scheduled_at.iso8601 == item["at"]
    end

    def finish!(actor, state, note = nil)
      raise Catalog::Error, "请假已结束或已处理" unless Leave.active?(data) && (state == "withdrawn" || data["status"] == "pending")
      if state == "approved" && data["items"].any? { |item| !item["result"] || item["result"] == "reject" }
        raise Catalog::Error, "请先逐单处理，仍需原人员履约时不能通过请假"
      end
      data["status"] = state
      save!(actor, state, note)
    end

    def process!(actor, row, operation, note)
      item = data["items"].find { |i| i["id"] == row.id }
      raise Catalog::Error, "请核对原安排与办理结果" unless item && Leave.options(data, item, row, @person.id).include?(operation)
      case operation
      when "withdraw"
        Dispatch.withdraw!(actor, row.id, version: row.lock_version, attempt: item["attempt"], reason: "unavailable")
      when "approve", "reject", "handover"
        Change.process_leave!(actor, row, operation: operation, note: note, leave: self)
      end
      item.merge!("result" => operation, "opinion" => note, "admin_id" => actor.id, "recorded_at" => Time.current.iso8601(6))
      save!(actor, "item", note, item)
    end

    def save!(actor, event, note = nil, item = nil)
      data["version"] += 1
      entry = { "action" => event, "at" => Time.current.iso8601(6), "actor" => actor.class.name, "actor_id" => actor.id,
        "order_id" => item&.fetch("id"), "result" => item&.fetch("result"), "note" => note }.compact
      (data["history"] ||= []) << entry
      rows = @person.schedule.fetch("leaves", []).reject { |r| r["no"] == number } + [ data ]
      @person.update!(profile: @person.profile.merge("schedule" => @person.schedule.merge("leaves" => rows)))
      log = Log.record!(source: actor.is_a?(User) ? "user" : "admin", actor: actor, target: @person, category: "personnel",
        action: "taker.leave_#{event}", details: data.slice("no", "start_at", "end_at", "status", "version").merge(entry.slice("order_id", "result")))
      InvitationNotice.enqueue(log) unless item
      data["version"]
    end
  end
end
