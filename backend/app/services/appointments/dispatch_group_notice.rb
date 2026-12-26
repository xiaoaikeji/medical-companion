module Appointments
  class DispatchGroupNotice
    EVENT = DispatchGroup::EVENT
    TEXT = "【派单超时】\n------------------------\n订单尾号：{order_tail}\n请到后台重新安排。"
    class Skip < Notifications::Error; end

    # The template editor accepts free text for other events. Here even a
    # literal pasted into it must not put a name, phone or full number in chat.
    def self.validate!(messages)
      message = messages.sole if messages.is_a?(Array) && messages.size == 1
      text = message.dig("content", "text") if message.is_a?(Hash) && message["type"] == "text"
      if text.is_a?(String) && text.bytesize <= DispatchGroup::Channel::MAX_TEXT_BYTES &&
          Notifications::Variables.names(text) == [ "order_tail" ] && text.gsub(/[【】：:，,。！!\s-]/, "") == "派单超时订单尾号{order_tail}请到后台重新安排"
        return
      end
      raise Notifications::FieldError.new("派单超时只发一条，请使用「派单超时，订单尾号 {order_tail}，请到后台重新安排」。", field: "text", message_index: 0)
    end

    # Called only by the original timeout transition under the order lock.
    # Do not recover notifications from old logs or the read-only task list.
    def self.publish(order, event)
      Notification.transaction(requires_new: true) do
        next unless GroupNoticeTemplate.exists?(event: EVENT, enabled: true)
        # Match the order used to edit or rotate the configured robot.
        Notification.connection.execute("SELECT pg_advisory_xact_lock(71020012)")
        Notification.connection.execute("SELECT pg_advisory_xact_lock(71020013)")
        group = DispatchGroup.new
        approval = group.approval
        next unless eligible?(order, event, approval)
        template = group.active
        validate!(template.messages)
        context = proof(event, template, approval)
        Notifications::GroupNotice.publish(EVENT, order, idempotency_key: order.assignment.fetch("attempt_no"), context: context) do
          { order_tail: order.order_no.last(4) }
        end
      end
    rescue StandardError
      Notifications::GroupNotice.record_skip(EVENT, order, "通知生成或登记失败")
    end

    def self.eligible?(order, event, approval)
      return false unless order && event&.persisted? && approval && approval.id < event.id && event.target_type == "Order" && event.target_id == order.id &&
        event.category == "appointment" && event.source == "system" && event.status == "success" && event.action == EVENT &&
        event.details["order_no"] == order.order_no && BusinessNumber::FORMAT.match?(order.order_no) &&
        Dispatch.settled?(order) && order.taker_id.nil?
      round = order.assignment
      attempt = round["attempt_no"]
      return false unless attempt.is_a?(String) && BusinessNumber::FORMAT.match?(attempt) &&
        round["status"] == "withdrawn" && round["reason"] == "timeout" && round["previous_taker_id"].present? &&
        round["previous_taker_id"] == event.details["taker_id"] && round["ended_at"] &&
        event.details.slice("attempt_no", "kind", "deadline", "invited_at", "accept_minutes", "reason") ==
          round.slice("attempt_no", "kind", "deadline", "invited_at", "accept_minutes", "reason") &&
        Dispatch::KINDS.key?(round["kind"]) && round["accept_minutes"].is_a?(Integer) && round["accept_minutes"].positive? &&
        order.invitation_due == Time.zone.iso8601(round.fetch("invited_at")) + round["accept_minutes"].minutes &&
        approval.created_at <= order.invitation_due && order.invitation_due <= Time.zone.iso8601(round["ended_at"]) && order.invitation_due <= Time.current

      invitation = Log.where(target_type: "Order", target_id: order.id, category: "appointment", action: "appointment.invited", status: "success")
        .order(id: :desc).first
      fields = %w[order_no taker_id attempt_no kind deadline invited_at accept_minutes]
      return false unless invitation && invitation.id < event.id && invitation.details.slice(*fields) == event.details.slice(*fields)

      scope = Order.appointments.where(id: order.id, app_id: App.wechat_mini_programs.select(:id))
      Admins::FulfillmentTasks.orders(scope, Time.current)
        .where("work.issue = 'timeout' AND work.no = ?", attempt).exists?
    end

    def self.proof(event, template, approval)
      { "event_id" => event.id, "approval_id" => approval.id, "template_id" => template.id,
        "revision" => template.revision, "updated_at" => template.updated_at.iso8601(6) }
    end

    def self.deliverable?(row)
      Order.uncached do
        target = row.payload.fetch("target")
        original = target["context"]
        return false unless row.event == EVENT && original.is_a?(Hash) && original["event_id"].is_a?(Integer) && row.subject_type == "Order" &&
          target["channel_type"] == "wecom_group"
        group = DispatchGroup.new
        approval = group.approval
        template = group.active
        return false unless approval && target["channel_key"] == group.channel && target["generation"] == template.generation
        event = Log.find_by(id: original["event_id"])
        order = Order.find_by(id: row.subject_id)
        return false unless eligible?(order, event, approval) && original == proof(event, template, approval)
        first = Notification.where(event: EVENT, subject: order).where("payload #>> '{target,context,event_id}' = ?", event.id.to_s).minimum(:id)
        return false unless first == row.id && target["sequence_scope"] == group.channel
        validate!(template.messages)
        fields = Notifications::EventCatalog.fetch(EVENT).fetch("fields")
        row.messages == Notifications::GroupNotice.render(template.messages, fields: fields, data: { order_tail: order.order_no.last(4) })
      end
    rescue Notifications::Error, ArgumentError, KeyError, TypeError
      false
    end

    # A different administrator can request a retry. The original template
    # approval alone does not authorize that later action.
    def self.retry_current?(row)
      return true unless row.status == "sending" && row.results.any? { |result| result["history"].present? }

      entry = Log.where(target_type: "Notification", target_id: row.id, category: "notification", source: "admin",
        action: "notification.retry", status: "success", actor_type: "Admin").order(id: :desc).first
      return false unless entry && entry.details["message_ids"] == row.messages.pluck("id")

      actor = Admin.find_by(id: entry.actor_id)
      actor && Admins::UserAccess.new(actor).global_admin?
    end

    def self.check!(row)
      raise Skip, "派单、通知群或模板已变化，请核对当前安排" unless deliverable?(row) && retry_current?(row)
    end

    def self.check_retry!(row, actor, attempt)
      raise Notifications::Error, "无权补发此提醒" unless NoticeAccount.manager?(actor)
      unless row.status == "failed" && row.attempt_count.to_s == attempt.to_s
        raise Notifications::Error, "提醒结果已变化，请刷新后核对"
      end
      check!(row)
    end
  end
end
