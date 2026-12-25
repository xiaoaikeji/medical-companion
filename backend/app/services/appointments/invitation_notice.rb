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
      lead = Setting.find_by(key: "notifications")&.settings&.dig("events", REMINDER, "lead_minutes")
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
      return unless event.category == "appointment" && event.target_type == "Order" && (EVENTS.key?(event.action) || Change::ACTIONS.key?(event.action))
      return if reminder && event.action != "appointment.invited"
      key = reminder ? REMINDER : event.action

      Order.transaction do
        order = Order.lock.find(event.target_id)
        next change_notice(order, event) if Change::ACTIONS.key?(event.action)
        attempt = event.details["attempt_no"]
        notice = Compensation::EVENTS.key?(event.action)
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
        elsif event.action == SUBMITTED
          next unless order.status == "pending_completion" && order.fulfillment["completion_submitted_at"] &&
            order.fulfillment["reminder"] == "pending" && order.fulfillment["completion_blocks"].blank?
          recipient = [ :buyer, order.user_id ]
          text = EVENTS.fetch(SUBMITTED)
        elsif request
          data = Materials.current(order)
          next unless data && data["request_id"] == request && data["progress"].in?(%w[missing consent])
          if event.action == "appointment.material_overdue"
            next unless data["overdue_at"]
            recipient = [ :desk, order.app_id ]
          else
            due = Time.zone.iso8601(data["due_at"]) if data["due_at"]
            next if due && due <= Time.current
            if event.action == Materials::REMINDER
              lead = Materials.reminder_minutes
              next unless due && lead.is_a?(Integer) && lead.positive? && Time.current >= due - lead.minutes
            end
            recipient = [ :buyer, order.user_id ]
          end
          text = EVENTS.fetch(event.action)
        elsif order.assignment["attempt_no"] != attempt
          next
        elsif event.action == "appointment.accepted"
          next unless PatientOrders.facts(order).eligible && order.taker_id == event.details["taker_id"]
          recipient = [ :buyer, order.user_id ]
          text = "服务人员已接单，请回到订单查看安排"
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

        next if recipient.first == :buyer && !User.where(id: order.user_id, status: "active").exists?
        target = verified_target(order, recipient)
        next :pending unless target
        Notifications.dispatch(event: key, subject: order, target: target,
          messages: [ { id: "assignment", type: "text", content: { text: text } } ],
          idempotency_key: [ (notice ? event.id : request || attempt || event.id), *recipient ].join("."))
      end
    end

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

    def self.change_notice(order, event)
      last = order.details.fetch("arrangement_history", []).last
      return unless last && last["version"] == event.details["version"] &&
        (Materials.open?(order) || event.action == "appointment.refund_review" || order.status == "in_service")
      recipients = case event.action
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
      else return
      end
      pending = false
      recipients.each do |recipient|
        next if recipient.first != :desk && !User.exists?(id: recipient.last, status: "active")
        text = if recipient.first == :taker && recipient.last != order.assignment["taker_user_id"]
          "原服务安排已解除"
        elsif event.action == "appointment.change_proposed"
          "有新的预约方案，请回到原单核对并答复"
        else
          "预约安排有更新，请核对最新办理进度"
        end
        target = verified_target(order, recipient)
        unless target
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
