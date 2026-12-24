module Appointments
  # The immutable business event is also the retry reference. No channel is
  # bound until we can verify a recipient and their current subscription.
  class InvitationNotice
    REMINDER = "appointment.invitation_reminder"
    EVENTS = { "appointment.accepted" => "本人已接单", "appointment.declined" => "人员拒接",
      "appointment.material_needed" => "请回到订单补充资料或确认授权",
      Materials::REMINDER => "请及时回到订单补充资料或确认授权",
      "appointment.material_overdue" => "材料补交已超时，请跟进", REMINDER => "待接单提醒", "appointment.invited" => "新的接单邀请", "appointment.withdrawn" => "邀请已撤回",
      "appointment.timed_out" => "接单超时，请重新安排", "appointment.dispatch_review" => "原安排待核实" }.freeze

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
      event = Log.find_by(id: log_id, category: "appointment", target_type: "Order", action: EVENTS.keys)
      return unless event && (!reminder || event.action == "appointment.invited")
      key = reminder ? REMINDER : event.action

      Order.transaction do
        order = Order.lock.find(event.target_id)
        attempt = event.details["attempt_no"]
        next unless Materials.open?(order)
        request = event.details["request_id"]
        if request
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
          idempotency_key: [ request || attempt || event.id, *recipient ].join("."))
      end
    end

    # Do not infer a worker's OpenID or a support group from the buyer's app.
    def self.verified_target(_order, _recipient) = nil
    private_class_method :verified_target
  end
end
