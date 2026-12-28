module Appointments
  # A proposal is a versioned intention, never another booking or a reservation.
  class Change
    ACTIONS = {
      "appointment.change_requested" => "申请变更安排", "appointment.change_proposed" => "提出变更方案",
      "appointment.change_received" => "下单人查看变更方案", "appointment.change_applied" => "下单人确认变更",
      "appointment.change_declined" => "下单人拒绝方案", "appointment.change_expired" => "变更方案超时",
      "appointment.change_closed" => "保留原安排", "appointment.refund_review" => "无法履约转全退核实",
      "appointment.exit_requested" => "申请退出", "appointment.exit_approved" => "同意退出",
      "appointment.exit_rejected" => "驳回退出", "appointment.handover" => "登记人工交接"
    }.freeze
    STATES = { "requested" => "待核定方案", "proposed" => "待下单人查看", "received" => "待下单人确认",
      "applied" => "已确认变更", "kept" => "保留原安排", "review" => "待重新协调", "refund" => "待核实取消与全退" }.freeze
    REASONS = { "platform" => "平台无法安排", "worker" => "人员无法履约", "declined" => "下单人不接受换人和改期" }.freeze
    OPEN = %w[requested proposed received review].freeze

    def self.before_start?(order)
      Materials.open?(order) && order.scheduled_at && !order.details.dig("fulfillment", "started_at")
    end

    def self.actionable?(order)
      before_start?(order) && !order.assignment["direct_pending"] && order.details.dig("change", "state") != "refund"
    end

    def self.handover?(order)
      order.status == "in_service" && order.details.dig("fulfillment", "started_at").present? && PatientOrders.facts(order).eligible
    end

    def self.unavailable?(order) = order.assignment["handoff"] == "review" && !order.taker_id

    def self.pending_exit?(order) = order.assignment.dig("exit", "status") == "pending"

    def self.note(value)
      raise Catalog::Error, "请填写原因或处理意见" unless value.is_a?(String) && value.strip.present?
      raise Catalog::Error, "请简述原因，勿填写证件号或联系方式" if value.size > 300 || value.match?(/(?:\d[\s-]*){7}/)
      value.strip
    end

    def self.staff(admin, id, version)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        row = scope.where(id: Directory.id(id))
        raise ActiveRecord::RecordNotFound unless row.exists?
        PaymentReceiver.locked(row) { |order| yield new(order, actor, version) }
      end
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      raise Catalog::Error, "安排已变化，请刷新后重查"
    end

    def self.options(admin, id, version:, at:)
      staff(admin, id, version) { |flow| flow.options(at) }
    end

    def self.propose!(admin, id, version:, ticket:)
      staff(admin, id, version) { |flow| flow.propose!(ticket) }
    end

    def self.resolve!(admin, id, version:, operation:, note: nil, origin: nil)
      staff(admin, id, version) do |flow|
        case operation
        when "approve", "reject" then flow.review_exit!(operation, note)
        when "handover" then flow.handover!(note)
        when "keep", "refund" then flow.resolve!(operation, note, origin)
        else raise Catalog::Error, "请核对处理方式"
        end
      end
    end

    def self.process_leave!(admin, order, operation:, note:, leave:)
      staff(admin, order.id, order.lock_version) do |flow|
        raise Patients::Denied unless leave.is_a?(Leave) && leave.affects?(order) && Leave.permitted?(Admins::UserAccess.new(Admin.find(admin.id)))
        case operation
        when "approve", "reject" then flow.review_exit!(operation, note, leave_no: leave.number)
        when "handover" then flow.handover!(note, leave_no: leave.number)
        else raise Catalog::Error, "请核对本单办理方式"
        end
      end
    end

    def self.owner(session, id, version)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |user|
        scope = Order.where(id: Directory.id(id), user_id: user.id)
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) { |order| yield new(order, user, version) }
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError
      raise Catalog::Error, "安排正在更新，请重新核实"
    end

    def self.request!(session, id, version:, kind:, reason: nil, at: nil)
      owner(session, id, version) { |flow| flow.request!(kind, reason, at) }
    end

    def self.receive!(session, id, version:)
      owner(session, id, version) { |flow| flow.receive! }
    end

    def self.respond!(session, id, version:, decision:, confirmed_duplicates: [])
      owner(session, id, version) { |flow| flow.respond!(decision, confirmed_duplicates) }
    end

    # A former worker may only read the outcome of their own exit request.
    def self.exit_result(session, id:, attempt:)
      raise Patients::Denied unless session.is_a?(Patients::Session) && attempt.is_a?(String) && attempt.present?
      session.transaction do |user, identity|
        person = Taker.live.lock("FOR SHARE NOWAIT").find_by!(user_id: user.id, status: [ 1, 4 ])
        raise Patients::Denied unless InvitationAccess.verified?(identity, person)
        order = Order.lock("FOR SHARE NOWAIT").find(id)
        entry = order.details.fetch("arrangement_history", []).reverse.find do |event|
          event["action"].in?(%w[exit_requested exit_approved exit_rejected]) && event["attempt_no"] == attempt &&
            event["prior_worker"] == user.id && event["taker_id"] == person.id
        end
        raise Patients::Denied unless entry
        entry.fetch("exit").slice("status", "opinion")
      end
    end

    def self.exit!(session, id, version:, attempt:, reason:)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |user, identity|
        row = Order.lock("FOR UPDATE NOWAIT").find(Directory.id(id))
        person = Taker.live.lock.find_by!(user: user, id: row.taker_id, status: [ 1, 4 ])
        unless InvitationAccess.verified?(identity, person) && row.assignment["taker_user_id"] == user.id &&
            PatientOrders.facts(row).eligible && row.assignment["attempt_no"] == attempt
          raise Patients::Denied
        end
        new(row, user, version).exit!(reason)
      end
    rescue ActiveRecord::RecordNotFound
      raise Patients::Denied
    rescue ActiveRecord::LockWaitTimeout
      raise Catalog::Error, "安排正在更新，请重新核对"
    end

    def self.expire!(id)
      PaymentReceiver.locked(Order.where(id: id)) do |order|
        next unless actionable?(order)
        flow = new(order, nil, order.lock_version)
        flow.close!("change_expired") if flow.due?
      end
    end

    def self.follow_up!
      Order.where(status: %w[pending_confirmation scheduled]).where(<<~SQL.squish, now: Time.current).find_each do |row|
        (details#>>'{change,state}' = 'received' AND (details#>>'{change,due}')::timestamptz <= :now)
        OR (details#>>'{change,state}' = 'proposed' AND (details#>>'{change,at}')::timestamptz <= :now)
      SQL
        expire!(row.id)
      rescue Catalog::Error, ActiveRecord::LockWaitTimeout
        Rails.logger.warn("变更方案待复查 order_id=#{row.id}")
      end
    end

    private_class_method :new, :owner, :staff

    def initialize(order, actor, version)
      @order, @actor = order, actor
      stale! unless version == order.lock_version
      @plan = order.details.fetch("change", {})
      @assignment = order.assignment
      @prior_worker = @assignment["taker_user_id"]
    end

    def due?
      case @plan["state"]
      when "received" then Time.zone.iso8601(@plan.fetch("due")) <= Time.current
      when "proposed" then proposed_at <= Time.current
      else false
      end
    end

    def request!(kind, reason, at)
      editable!
      stale! if OPEN.include?(@plan["state"])
      case kind
      when "replace"
        raise Catalog::Error, "尚无指定或承接人员" unless original_id
        info = { "reason" => Change.note(reason) }
      when "reschedule"
        check_time!(at)
        stale! if at == @order.scheduled_at
        info = { "requested_start_at" => at.iso8601 }
      else raise Catalog::Error, "请核对变更类型"
      end
      @plan = original.merge(info, "kind" => kind, "state" => "requested")
      save!("change_requested")
    end

    def options(at)
      proposal_allowed!
      matches(at).people.filter_map do |person|
        next unless valid_choice?(at, person)
        token = verifier.generate(proof(at, person))
        Coordination::Choice.new("#{person.nickname} · ##{person.id}", token)
      end
    end

    def propose!(ticket)
      proposal_allowed!
      data = verifier.verified(ticket) if ticket.is_a?(String)
      stale! unless data.is_a?(Array) && data.first(3) == context
      at = Time.zone.at(data[3])
      person = matches(at, data[4]).people.first
      stale! unless person && valid_choice?(at, person) && data == proof(at, person)
      request = OPEN.include?(@plan["state"]) ? @plan.slice("kind", "reason", "requested_start_at") : {}
      @plan = original.merge(request).merge(
        "state" => "proposed", "at" => at.iso8601, "taker_id" => person.id, "user_id" => person.user_id,
        "nickname" => person.nickname, "minutes" => Coordination.minutes!)
      save!("change_proposed")
    end

    def receive!
      editable!
      stale! unless @plan["state"].in?(%w[proposed received])
      result = recheck!
      if @plan["state"] == "proposed"
        deadline = [ Time.current + @plan["minutes"].minutes, proposed_at ].min
        stale! unless deadline > Time.current
        @plan = @plan.merge("state" => "received", "due" => deadline.iso8601(6))
        save!("change_received")
      end
      { version: @order.lock_version, start_at: proposed_at, taker_id: @plan["taker_id"], nickname: @plan["nickname"],
        previous_start: @order.scheduled_at, previous_person: original_id, difference: 0, due: Time.zone.iso8601(@plan["due"]),
        duplicates: result.duplicates }
    end

    def respond!(decision, duplicates)
      editable!
      stale! unless @plan["state"] == "received" && original.all? { |key, value| @plan[key] == value }
      case decision
      when :decline then close!("change_declined")
      when :decline_all
        confirmed_loss = unavailable? && (@assignment.dig("exit", "status") == "approved" || @assignment["status"] == "declined")
        (confirmed_loss || no_candidates?) ? refund!("declined", "下单人拒绝换人及改期") : close!("change_declined")
      when :agree
        result = recheck!
        raise Matching::Conflict, "相同项目已有重叠预约，请重新核对" unless result.duplicates == duplicates
        stale! if due?
        apply!(result.people.first)
      else raise Patients::Denied
      end
    end

    def exit!(reason)
      verify!
      stale! if Change.pending_exit?(@order)
      @assignment = @assignment.merge("exit" => { "status" => "pending", "reason" => Change.note(reason),
        "attempt_no" => @assignment["attempt_no"] })
      save!("exit_requested")
    end

    def review_exit!(operation, note, leave_no: nil)
      verify!
      stale! unless PatientOrders.facts(@order).eligible
      exit_data = @assignment.fetch("exit", {})
      stale! unless leave_no || (exit_data["status"] == "pending" && exit_data["attempt_no"] == @assignment["attempt_no"])
      approved = operation == "approve"
      decision = exit_data.merge("status" => approved ? "approved" : "rejected",
        "attempt_no" => @assignment["attempt_no"], "opinion" => Change.note(note), "leave_no" => leave_no).compact
      @assignment = @assignment.merge("exit" => decision)
      if approved
        @plan = original.merge("state" => "review")
        release!
      end
      save!(approved ? "exit_approved" : "exit_rejected")
    end

    def handover!(note, leave_no: nil)
      stale! unless Change.handover?(@order)
      opinion = Change.note(note)
      current = @assignment["handover"]
      if current && current["status"] == "manual"
        leave_no ||= current["leave_no"]
        if repeated_handover?(current, opinion, leave_no)
          # Leave.process! still records the review in this transaction. Link the
          # current assignment without changing the original handover history.
          if leave_no && !current["leave_no"]
            linked = @assignment.merge("handover" => current.merge("leave_no" => leave_no))
            @order.update!(details: @order.details.merge("assignment" => linked))
          end
          return @order.lock_version
        end
      end
      @assignment = @assignment.merge("handover" => { "status" => "manual", "opinion" => opinion,
        "leave_no" => leave_no, "at" => Time.current.iso8601(6) }.compact)
      save!("handover")
    end

    def resolve!(operation, note, origin)
      verify!
      if operation == "keep"
        stale! unless OPEN.include?(@plan["state"]) && !unavailable? && @order.taker_id && !Change.pending_exit?(@order)
        @plan = @plan.merge("opinion" => Change.note(note))
        close!("change_closed")
      else
        stale! unless origin.in?(%w[platform worker]) && (unavailable? || (origin == "platform" && no_candidates?))
        refund!(origin, Change.note(note))
      end
    end

    def close!(event)
      review = unavailable? || Dispatch.manual?(@order)
      @plan = @plan.except("due").merge("state" => review ? "review" : "kept")
      save!(event)
    end

    private

    def repeated_handover?(current, opinion, leave_no)
      return false if current["opinion"] != opinion || (current["leave_no"] && current["leave_no"] != leave_no)

      last = @order.details.fetch("arrangement_history", []).reverse_each.find { |item| item["action"] == "handover" }
      last && last["attempt_no"] == @assignment["attempt_no"] && last["taker_id"] == @order.taker_id &&
        last["actor"] == @actor.class.name && last["actor_id"] == @actor.id &&
        last.dig("handover", "at") == current["at"] && last.dig("handover", "opinion") == opinion
    end

    def verify!
      stale! unless Change.actionable?(@order) && User.lock("FOR SHARE NOWAIT").exists?(id: @order.user_id, status: "active") &&
        Patient.active.lock("FOR SHARE NOWAIT").exists?(id: @order.patient_id, user_id: @order.user_id)
      Settlement.new(@order).verify_settled!
    end

    def no_candidates?
      Dispatch.manual?(@order) && matches(@order.scheduled_at).people.empty?
    end

    def proposal_allowed!
      editable!
      stale! unless OPEN.include?(@plan["state"]) || unavailable? || @order.taker_id || no_candidates?
    end

    def editable!
      verify!
      stale! if due? || Change.pending_exit?(@order)
      if @order.invited?(@assignment["attempt_no"]) && @order.invitation_due <= Time.current
        raise Catalog::Error, "请先核对本轮已超时的邀请"
      end
    end

    def stale! = raise(Catalog::Error, "安排已变化或方案已过期，请刷新后重新核对")
    def unavailable? = Change.unavailable?(@order)
    def original_id = @order.taker_id || @assignment["previous_taker_id"] || @order.coordination["taker_id"] || @assignment["requested_taker_id"]
    def original
      { "current_id" => @order.taker_id, "from_id" => original_id, "from_at" => @order.scheduled_at.iso8601,
        "round" => @assignment["attempt_no"], "prior_status" => @assignment["status"] }
    end
    def proposed_at = Time.zone.iso8601(@plan.fetch("at"))
    def verifier = Rails.application.message_verifier("appointment-change")
    def context = [ @actor.id, @order.id, @order.lock_version ]
    def proof(at, person) = [ *context, at.to_i, person.id, person.user_id, person.nickname, Coordination.minutes! ]

    def check_time!(at)
      raise Catalog::Error, "请选择有效的预约日期和开始时间" unless at.is_a?(Time) && at > Time.current && at.sec.zero? && at.subsec.zero?
    end

    def valid_choice?(at, person)
      return false if OPEN.include?(@plan["state"]) && @plan["kind"] == "replace" && person.id == original_id
      return false if person.id == @order.taker_id && @assignment["taker_user_id"] != person.user_id
      at != @order.scheduled_at || person.id != original_id || unavailable?
    end

    def matches(at, id = nil)
      check_time!(at)
      Pricing.lock_rules!
      Settlement.new(@order).verify_settled!(at: at)
      Matching.for_order(@order, at, requested: id, exclusive: id.present?, redemption: @order.checkout["choice"] == "card",
        dispatch: at == @order.scheduled_at)
    end

    def recheck!
      stale! unless original.all? { |key, value| @plan[key] == value }
      ids = [ @order.taker_id, original_id, @plan["taker_id"] ].compact.uniq
      Taker.where(id: ids).order(:id).lock.load
      result = matches(proposed_at, @plan.fetch("taker_id"))
      person = result.people.first
      stale! unless person && valid_choice?(proposed_at, person) && person.user_id == @plan["user_id"] && person.nickname == @plan["nickname"]
      result
    end

    def clear_arrival!
      Fulfillment.archive!(@order)
      @assignment = @assignment.except("verification", "checkin", "sign_in", "verification_code", "checkin_authorization")
      @order.details = @order.details.except("verification", "checkin", "sign_in", "verification_code", "checkin_authorization")
        .merge("arrangement_revision" => @order.details.fetch("arrangement_revision", 0) + 1)
    end

    def release!
      @released = @order.taker_id || original_id
      Taker.lock.find(@released) if @released
      clear_arrival!
      @assignment = @assignment.except("accepted_at", "accepted_scope", "invited_taker_id", "taker_user_id",
        "direct_pending", "deadline", "invited_at", "reason", "review_reason", "status", "kind")
        .merge("handoff" => "review", "previous_taker_id" => @released)
      @assignment["hold"] = @assignment["hold"].merge("status" => "released") if @assignment["hold"]
      @order.assign_attributes(taker: nil, status: "pending_confirmation")
      if (data = @order.details["materials"])
        @order.details["materials"] = data.merge("assignment" => nil, "authorized_documents" => [], "revisions" => {})
      end
    end

    def apply!(person)
      retain = person.id == @order.taker_id && PatientOrders.facts(@order).eligible
      retain ? clear_arrival! : release!
      @assignment = @assignment.except("exit").merge("handoff" => "replace") unless retain
      @order.scheduled_at = proposed_at
      @plan = @plan.merge("state" => "applied", "confirmed_at" => Time.current.iso8601(6))
      save!("change_applied")
      Dispatch.reinvite!(@order, @actor, person) unless retain
      Materials.refresh!(@order)
      @order.lock_version
    end

    def refund!(origin, note)
      party = { "platform" => "platform", "worker" => "taker" }.fetch(origin, "unknown")
      Cancellation.capture!(@order, @actor, origin, note, party: party)
      @plan = original.merge(@plan.slice("kind", "reason", "requested_start_at", "at", "taker_id", "nickname"))
      release!
      @assignment = @assignment.except("handoff")
      @order.status = "cancelled"
      @plan = @plan.merge("state" => "refund", "responsibility" => origin, "opinion" => note)
      Redemption.cancel!(@order, origin) { save!("refund_review") }
      Cancellation.finish!(@order)
      @order.lock_version
    end

    def save!(event)
      previous = @order.details.dig("change", "state")
      stamp = Time.current.iso8601(6)
      arrangement = event.start_with?("change_") || event == "refund_review" ? @plan : {}
      fields = { "order_no" => @order.order_no, "attempt_no" => @assignment["attempt_no"], "taker_id" => @released || @order.taker_id,
        "from_id" => arrangement["from_id"] || @released || @order.taker_id,
        "from_at" => arrangement["from_at"] || @order.scheduled_at.iso8601,
        "to_id" => arrangement["taker_id"], "to_at" => arrangement["at"] || arrangement["requested_start_at"],
        "before" => previous, "after" => @plan["state"], "version" => @order.lock_version + 1 }.compact
      entry = fields.merge("prior_worker" => @prior_worker, "action" => event, "recorded_at" => stamp, "actor" => @actor&.class&.name, "actor_id" => @actor&.id,
        "change" => @plan, "exit" => @assignment["exit"], "handover" => @assignment["handover"]).compact
      history = @order.details.fetch("arrangement_history", []) + [ entry ]
      @order.update!(details: @order.details.merge("assignment" => @assignment, "change" => @plan, "arrangement_history" => history))
      if event == "exit_approved"
        Materials.refresh!(@order)
      end
      source = @actor.is_a?(User) ? "user" : (@actor ? "admin" : "system")
      fields.merge!(BookingReminder.snapshot(@order)) if event == "change_applied"
      log = Log.record!(source: source, actor: @actor, target: @order, category: "appointment", action: "appointment.#{event}", details: fields)
      BookingReminder.enqueue(log) if fields["booking_reminder"]
      InvitationNotice.enqueue(log)
      @order.lock_version
    end
  end
end
