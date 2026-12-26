module Notifications
  class GroupNotice
    def self.configured_key
      key = Notifications::WecomSettings.new.key
      key if key.is_a?(String) && key.match?(/\A[A-Za-z0-9-]{8,64}\z/)
    end

    def self.deliverable?(event, generation: 0)
      GroupNoticeTemplate.exists?(event: event, enabled: true, generation: generation) && configured_key.present?
    end

    def self.render(messages, fields:, data:)
      Notifications::Variables.render(messages, fields: fields, data: data, max_text_bytes: nil, keep_partial_lines: true)
    end

    # Persist the rendered snapshot with the triggering change, enqueue after commit.
    def self.publish(event, subject, idempotency_key:, after_notification_id: nil, context: nil)
      Notification.transaction(requires_new: true) do
        template = GroupNoticeTemplate.find_by(event: event, enabled: true)
        next unless template

        key = configured_key
        next unless key

        messages = render(template.messages, fields: Notifications::EventCatalog.fetch(event).fetch("fields"),
          data: yield)
        if messages.empty?
          record_skip(event, subject, "模板无可发内容")
          next
        end
        target = Notifications::Channels::WecomGroup.target(key).merge("generation" => template.generation, "template_name" => template.name)
        target["context"] = context if context
        target["after_notification_id"] = after_notification_id if after_notification_id
        Notifications.dispatch(event: event, subject: subject, messages: messages, target: target,
          idempotency_key: idempotency_key)
      end
    rescue StandardError
      # This optional side effect has its own savepoint. Never log rendered user data.
      record_skip(event, subject, "通知生成或登记失败")
    end

    def self.record_skip(event, subject, reason)
      Log.transaction(requires_new: true) do
        Log.record!(category: "notification", action: "notification.group_skipped", source: "system",
          target: subject, status: "skipped", details: { event: event, reason: reason })
      end
    rescue StandardError
      Rails.logger.warn("群通知已跳过：#{reason} event=#{event} subject=#{subject.class.name}##{subject.id}")
    end
  end
end
