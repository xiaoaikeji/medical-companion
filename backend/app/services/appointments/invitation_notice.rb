module Appointments
  # The immutable business event is also the retry reference. No channel is
  # bound until we can verify a recipient and their current subscription.
  class InvitationNotice
    REMINDER = "appointment.invitation_reminder"
    SUBMITTED = "appointment.submitted"
    CANCELLED = "appointment.cancel_confirmed"
    EVENTS = Compensation::EVENTS.merge(CANCELLED => "原预约已取消，无需继续服务", SUBMITTED => "服务已结束，请回到原订单核对并确认完成", "appointment.accepted" => "本人已接单", "appointment.declined" => "人员拒接",
      "appointment.material_needed" => "请回到订单补充资料或确认授权",
      Materials::REMINDER => "请及时回到订单补充资料或确认授权",
      "appointment.material_overdue" => "材料补交已超时，请跟进", REMINDER => "待接单提醒", "appointment.invited" => "新的接单邀请", "appointment.withdrawn" => "邀请已撤回",
      "appointment.timed_out" => "接单超时，请重新安排", "appointment.dispatch_review" => "原安排待核实").freeze

    def self.enqueue(log)
      ActiveRecord.after_all_transactions_commit do
        if log.action == "appointment.invited"
          deadline = Time.zone.iso8601(log.details.fetch("deadline"))
          AppointmentDispatchWorker.perform_at(deadline, log.target_id, log.details.fetch("attempt_no"))
          at = reminder_at(log, deadline)
          AppointmentNoticeWorker.perform_at(at, log.id, true) if at && at > Time.current
        end
        AppointmentNoticeWorker.perform_async(log.id)
      rescue StandardError => error
        Rails.logger.warn("派单提醒待复查 log_id=#{log.id} #{error.class}")
      end
    end

    def self.reminder_at(event, deadline)
      lead = Notifications.lead_minutes(REMINDER)
      return unless lead.is_a?(Integer) && lead.positive? && lead < event.details["accept_minutes"]
      deadline - lead.minutes
    end

    def self.publish(log_id, reminder = false)
      event = Log.find_by(id: log_id)
      return unless event
      if event.category == "personnel" && event.target_type == "Taker" && Leave::ACTIONS.key?(event.action)
        return leave_notice(event) unless reminder
        return
      end
      return unless event.category == "appointment" && event.target_type == "Order"
      progress = BuyerProgress::ACTIONS.key?(event.action) || event.action == CoordinationNotice::EVENT
      return unless progress || EVENTS.key?(event.action) || Change::ACTIONS.key?(event.action) || event.action == ContactChange::EVENT
      return if reminder && event.action != "appointment.invited"
      key = reminder ? REMINDER : event.action

      Order.transaction do
        order = Order.lock.find(event.target_id)
        next contact_notice(order, event) if event.action == ContactChange::EVENT
        next BuyerNotice.new(order, event).queue if progress
        next change_notice(order, event) if Change::ACTIONS.key?(event.action)
        attempt = event.details["attempt_no"]
        notice = Compensation::EVENTS.key?(event.action)
        if BuyerNotice::EVENTS.key?(event.action) && !current_buyer_event?(order, event)
          next BuyerNotice.new(order, event).skip
        end
        next unless notice || Materials.open?(order) || event.action.in?([ SUBMITTED, CANCELLED ])
        request = event.details["request_id"]
        if notice
          claim = order.compensation
          next unless order.status == "cancelled" && claim && claim["attempt_no"] == attempt &&
            claim["user_id"] == order.cancellation["taker_user_id"] && claim["taker_id"] == event.details["taker_id"]
          if event.action == "appointment.compensation_requested"
            next unless claim["status"] == "pending"
            recipient = [ :desk, order.app_id ]
            text = "原预约有补偿申请，请核实"
          else
            next unless event.action == "appointment.compensation_#{claim['status']}" && User.exists?(id: claim["user_id"], status: "active")
            recipient = [ :taker, claim["user_id"] ]
            text = "补偿申请已处理，请查看原申请"
          end
        elsif event.action == CANCELLED
          facts = order.cancellation
          next unless order.status == "cancelled" && attempt && facts["attempt_no"] == attempt && facts["taker_user_id"] &&
            facts["taker_id"] == event.details["taker_id"] && facts["taker_user_id"] != order.user_id
          person = Taker.live.lock.find_by(id: facts["taker_id"], user_id: facts["taker_user_id"])
          next unless person && User.exists?(id: person.user_id, status: "active")
          recipient = [ :taker, person.user_id ]
          text = EVENTS.fetch(CANCELLED)
        elsif BuyerNotice::EVENTS.key?(event.action)
          recipient = [ :buyer, order.user_id ]
          text = BuyerNotice::EVENTS.fetch(event.action).last
        elsif request
          data = Materials.current(order)
          next unless event.action == "appointment.material_overdue" && data && data["request_id"] == request &&
            data["progress"].in?(%w[missing consent]) && data["overdue_at"]
          recipient = [ :desk, order.app_id ]
          text = EVENTS.fetch(event.action)
        elsif order.assignment["attempt_no"] != attempt
          next
        elsif event.action == "appointment.invited"
          next unless order.active_invitation?(attempt) && order.taker_id == event.details["taker_id"]
          if reminder
            at = reminder_at(event, order.invitation_due)
            next unless at && Time.current >= at
          end
          person = Taker.live.lock.find_by(id: order.taker_id, status: 1, user_id: order.assignment["taker_user_id"])
          next unless person && User.lock("FOR SHARE NOWAIT").exists?(id: person.user_id, status: "active")
          recipient = [ :taker, person.user_id ]
          text = "#{reminder ? '接单即将截止' : '收到接单邀请'}，请在#{order.invitation_due.strftime('%Y-%m-%d %H:%M:%S')}前答复"
        else
          next if order.taker_id || !order.assignment["handoff"].in?(%w[dispatch review])
          recipient = [ :desk, order.app_id ]
          text = EVENTS.fetch(event.action)
        end

        target = verified_target(order, recipient)
        next BuyerNotice.new(order, event).queue if !target && recipient.first == :buyer
        if !target && event.action == "appointment.invited" && recipient.first == :taker
          next StaffNotice.new(order, event, key, recipient.last).queue
        end
        next :pending unless target
        Notifications.dispatch(event: key, subject: order, target: target,
          messages: [ { id: "assignment", type: "text", content: { text: text } } ],
          idempotency_key: [ (notice ? event.id : request || attempt || event.id), *recipient ].join("."))
      end
    end

    def self.contact_recipient(order, event)
      last = order.latest_contact_change
      return unless event.source == "user" && event.status == "success" && event.actor_type == "User" &&
        event.actor_id == order.user_id && Materials.open?(order) && !order.fulfillment["started_at"] &&
        last && last["user_id"] == order.user_id && last["taker_user_id"] &&
        event.details == last.slice("version", "attempt_no", "taker_id") &&
        last["attempt_no"] == order.assignment["attempt_no"] && last["taker_id"] == order.taker_id &&
        User.lock("FOR SHARE NOWAIT").exists?(id: order.user_id, status: "active") &&
        Patient.active.lock("FOR SHARE NOWAIT").exists?(id: order.patient_id, user_id: order.user_id) &&
        ContactChange.recipient(order) == last["taker_user_id"]

      last["taker_user_id"]
    end

    def self.contact_notice(order, event)
      worker = contact_recipient(order, event)
      return unless worker
      recipient = [ :taker, worker ]
      target = verified_target(order, recipient)
      return StaffNotice.new(order, event, event.action, worker).queue unless target
      Notifications.dispatch(event: event.action, subject: order, target: target,
        messages: [ { id: "contact", type: "text", content: { text: "本单联系方式或备注有更新，请回到原预约查看" } } ],
        idempotency_key: [ event.id, *recipient ].join("."))
    end
    private_class_method :contact_notice

    def self.leave_notice(event)
      Taker.transaction do
        person = Taker.live.lock.find_by(id: event.target_id)
        next unless person
        leave = person.schedule.fetch("leaves", []).find { |row| row["no"] == event.details["no"] }
        next unless leave && event.details["status"] == Leave.status(leave)
        if event.action.in?(%w[taker.leave_requested taker.leave_withdrawn])
          recipient = [ :desk, person.id ]
        elsif event.action.in?(%w[taker.leave_approved taker.leave_rejected])
          next unless person.user_id == leave["user_id"] && User.exists?(id: person.user_id, status: "active")
          recipient = [ :taker, person.user_id ]
        else
          next
        end
        target = verified_target(person, recipient)
        next :pending unless target
        Notifications.dispatch(event: event.action, subject: person, target: target,
          messages: [ { id: "leave", type: "text", content: { text: "请假申请有更新，请查看处理结果" } } ],
          idempotency_key: [ event.id, *recipient ].join("."))
      end
    end
    private_class_method :leave_notice

    # Shared by initial routing and the last check before a template is sent.
    def self.current_buyer_event?(order, event)
      return false if order.supplement? || event.status != "success" || event.details["order_no"] != order.order_no
      return BuyerProgress.new(order, event).current? if BuyerProgress::ACTIONS.key?(event.action)
      return CoordinationNotice.current?(order, event) if event.action == CoordinationNotice::EVENT
      return BookingReminder.current?(order, event) if event.action == BookingReminder::EVENT
      if Change::ACTIONS.key?(event.action)
        last = order.details.fetch("arrangement_history", []).last
        return false unless last && last["action"] == event.action.delete_prefix("appointment.")
        return false if event.action == "appointment.change_proposed" && order.details.dig("change", "state") != "proposed"
        return change_targets(order, event)&.include?([ :buyer, order.user_id ])
      end
      if event.action == SUBMITTED
        data = order.fulfillment
        return order.status == "pending_completion" && data["completion_submitted_at"] && data["reminder"] == "pending" &&
          data["completion_due_at"] && Time.zone.iso8601(data["completion_due_at"]).future? &&
          data["completion_blocks"].blank? && CompletionClock.new(order, Order.for_parents(order.id)).blockers.empty?
      end
      return false unless Materials.open?(order)
      # A reschedule can retain both the worker and the accepted attempt.
      return false if Log.where(category: "appointment", target_type: "Order", target_id: order.id, status: "success",
        action: %w[appointment.change_applied appointment.exit_approved]).where("id > ?", event.id).exists?
      if event.action == "appointment.accepted"
        return PatientOrders.facts(order).eligible && order.assignment["attempt_no"] == event.details["attempt_no"] &&
          order.taker_id == event.details["taker_id"] && order.assignment["taker_user_id"] == event.actor_id && event.actor_type == "User" &&
          Taker.live.exists?(id: order.taker_id, user_id: event.actor_id)
      end
      data = Materials.current(order)
      return false unless data && data["request_id"].present? && data["request_id"] == event.details["request_id"] &&
        data["progress"].in?(%w[missing consent])
      due = Time.zone.iso8601(data["due_at"]) if data["due_at"]
      return false if due && due <= Time.current
      return true if event.action == "appointment.material_needed"
      lead = Materials.reminder_minutes
      event.action == Materials::REMINDER && due && lead.is_a?(Integer) && lead.positive? && Time.current >= due - lead.minutes
    end

    def self.change_targets(order, event)
      last = order.details.fetch("arrangement_history", []).last
      return unless last && last["version"] == event.details["version"] &&
        (Materials.open?(order) || event.action == "appointment.refund_review" || order.status == "in_service")
      case event.action
      when "appointment.change_requested", "appointment.exit_requested", "appointment.refund_review"
        [ [ :desk, order.app_id ] ]
      when "appointment.change_proposed"
        plan = order.details.fetch("change")
        return if Change.pending_exit?(order) || Time.zone.iso8601(plan["at"]) <= Time.current ||
          plan["current_id"] != order.taker_id || plan["round"] != order.assignment["attempt_no"] ||
          plan["prior_status"] != order.assignment["status"]
        [ [ :buyer, order.user_id ] ]
      when "appointment.change_applied", "appointment.exit_approved", "appointment.exit_rejected"
        targets = [ [ :buyer, order.user_id ] ]
        old = event.details["taker_id"]
        owner = last["prior_worker"]
        if owner && Taker.live.exists?(id: old, user_id: owner)
          targets << [ :taker, owner ]
        end
        targets
      when "appointment.change_expired", "appointment.change_declined"
        [ [ :desk, order.app_id ] ]
      end
    end
    private_class_method :change_targets

    def self.change_notice(order, event)
      recipients = change_targets(order, event)
      unless recipients
        BuyerNotice.new(order, event).skip if BuyerNotice::EVENTS.key?(event.action)
        return
      end
      pending = false
      recipients.each do |recipient|
        next if recipient.first == :taker && !User.exists?(id: recipient.last, status: "active")
        if recipient.first == :taker && event.action == "appointment.change_applied"
          key = StaffChangeNotice.key(order, event, recipient.last)
          pending = true if key && StaffNotice.new(order, event, key, recipient.last).queue == :pending
          next
        end
        text = if recipient.first == :taker && recipient.last != order.assignment["taker_user_id"]
          StaffChangeNotice::TIPS.fetch(StaffChangeNotice::RELEASED)
        elsif event.action == "appointment.change_proposed"
          "有新的预约方案，请回到原单核对并答复"
        else
          StaffChangeNotice::TIPS.fetch(StaffChangeNotice::RESCHEDULED)
        end
        target = verified_target(order, recipient)
        unless target
          BuyerNotice.new(order, event).queue if recipient.first == :buyer
          pending = true
          next
        end
        Notifications.dispatch(event: event.action, subject: order, target: target,
          messages: [ { id: "arrangement", type: "text", content: { text: text } } ],
          idempotency_key: [ event.id, *recipient ].join("."))
      end
      :pending if pending
    end
    private_class_method :change_notice

    # Do not infer a worker's OpenID or a support group from the buyer's app.
    def self.verified_target(_order, _recipient) = nil
    private_class_method :verified_target
  end
end
