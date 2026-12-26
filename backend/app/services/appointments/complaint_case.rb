module Appointments
  # Only the original order holds the conversation. An affected supplement
  # carries a small reference for its own locked settlement checks.
  class ComplaintCase
    TYPES = %w[服务过程 收费问题 隐私安全 其他].freeze
    STATES = { "pending" => "待回应", "processing" => "处理中", "withdrawn" => "已撤销", "closed" => "已结案" }.freeze
    STEPS = { "reply" => "首次回应", "progress" => "反馈进展", "close" => "结案" }.freeze
    OPEN = %w[pending processing].freeze
    PUBLIC_FIELDS = %w[no type submitted_at respond_by resolve_by first_reply_at feedback_at withdrawn_at closed_at
      attachment_ids status version].freeze

    def self.all(order)
      cases = order.details.fetch("complaints", {})
      return [] unless cases.is_a?(Hash)
      cases.filter_map do |no, item|
        next unless item.is_a?(Hash) && item["no"] == no && BusinessNumber::FORMAT.match?(no) &&
          item["buyer_id"] == order.user_id && item["order_no"] == order.order_no && item["events"].is_a?(Array)
        new(order, item)
      end.sort_by { |task| -task.item["event_id"].to_i }
    end

    def self.find!(order, no)
      all(order).find { |task| task.item["no"] == no } || raise(Patients::Denied)
    end

    def self.for_row(row)
      items = row.details["complaints"]
      return items unless items.is_a?(Hash) && !items.key?("submitted_at")
      items.reject { |_, item| item.is_a?(Hash) && item["row_ids"].is_a?(Array) && !item["row_ids"].include?(row.id) }
    end

    # Preserve submitted evidence, receipt links and every past reply. Legacy
    # blockers without a submission receipt still belong to the original flow.
    def self.preserved?(past, current)
      prior = past["complaints"]
      if prior.is_a?(Hash)
        prior.each do |no, original|
          next unless original.is_a?(Hash) && original["event_id"] && original["no"] == no
          newer = current.dig("complaints", no)
          next if newer == original
          return false unless newer.is_a?(Hash) && OPEN.include?(original["status"]) &&
            newer["version"] == original["version"] + 1 && STATES.key?(newer["status"]) &&
            original.except("events", "version", "status", "operator_id").all? { |key, value| newer[key] == value }
          if original["events"]
            return false unless newer["events"].is_a?(Array) && newer["events"].size == newer["version"] &&
              newer["events"].take(original["version"]) == original["events"]
          end
        end
      end
      past.fetch("complaint_links", {}).all? do |number, refs|
        current.dig("complaint_links", number)&.take(refs.length) == refs
      end
    rescue TypeError, NoMethodError
      false
    end

    attr_reader :item

    def initialize(order, item)
      @order, @item = order, item
    end

    def open? = OPEN.include?(item["status"])
    def steps = item["first_reply_at"] ? STEPS.except("reply") : STEPS

    def overdue?(stage, now = Time.current)
      field, due = stage == :response ? %w[first_reply_at respond_by] : %w[feedback_at resolve_by]
      open? && !item[field] && Time.iso8601(item.fetch(due)) <= now
    end

    def history
      raise Patients::Denied unless item["events"].any? && item["events"].length == item["version"]
      item["events"].each_with_index.map do |event, index|
        raise Patients::Denied unless event["version"] == index + 1
        content = RefundReview.note_cipher.decrypt_and_verify(event.fetch("body"), purpose: purpose(event))
        raise Patients::Denied unless content.is_a?(Hash)
        event.except("body").merge(content)
      end
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, TypeError, KeyError
      raise Patients::Denied
    end

    def staff_history
      history
    rescue Patients::Denied
      nil
    end

    def progress
      events = history
      item.slice(*PUBLIC_FIELDS).merge("order_no" => @order.order_no, "order_version" => @order.lock_version,
        "description" => events.first.fetch("description"),
        "updates" => events.drop(1).map { |e| e.slice("step", "at", "reply", "next_step") })
    end

    def audit!(actor, event)
      Log.record!(category: "appointment", source: actor.is_a?(Admin) ? "admin" : "user", actor: actor,
        target: @order, action: "appointment.complaint_#{event}",
        details: { order_no: @order.order_no, complaint_no: item["no"], version: item["version"] })
    end

    def append!(actor, step, at, content)
      item["version"] += 1
      receipt = audit!(actor, step)
      item["event_id"] = receipt.id if step == "submitted"
      event = { "step" => step, "at" => at, "actor_id" => actor.id, "event_id" => receipt.id, "version" => item["version"] }
      event["body"] = RefundReview.note_cipher.encrypt_and_sign(content, purpose: purpose(event))
      item["events"] << event
    end

    def verify!(order_version, version)
      unless open? && @order.lock_version == order_version && item["version"] == version
        raise Catalog::Error, "原单或投诉已更新，请核对最新进度和经办记录"
      end
      history
    end

    def handle!(actor, step, reply:, next_step:, internal_note:, checked:, refund_no:)
      raise Catalog::Error, "请核对办理方式" unless steps.key?(step) && checked == "1"
      raise Catalog::Error, "请填写对外回复" if reply.blank?
      raise Catalog::Error, "请填写核实依据" if internal_note.blank?
      raise Catalog::Error, "反馈进展须写明后续安排" if step == "progress" && next_step.blank?
      raise Catalog::Error, "请核对后续安排" if step != "progress" && next_step.present?
      content = { "reply" => Change.note(reply), "internal_note" => Change.note(internal_note) }
      content["next_step"] = Change.note(next_step) if step == "progress"
      content["refund_no"] = refund_no if refund_no.present?
      now = Time.current.iso8601(6)
      item["operator_id"] = actor.id
      item["first_reply_at"] ||= now
      item["feedback_at"] ||= now unless step == "reply"
      item["status"] = step == "close" ? "closed" : "processing"
      item["closed_at"] = now if step == "close"
      append!(actor, step, now, content)
    end

    def withdraw!(actor)
      now = Time.current.iso8601(6)
      item.merge!("withdrawn_by" => actor.id, "withdrawn_at" => now, "status" => "withdrawn")
      append!(actor, "withdrawn", now, {})
    end

    private

    def purpose(event)
      [ "complaint", @order.id, @order.user_id, @order.order_no,
        *item.values_at("no", "key", "type", "submitted_at", "attachment_ids", "row_ids", "event_id", "respond_by", "resolve_by"),
        *event.values_at("version", "actor_id", "step", "at", "event_id") ].to_json
    end
  end
end
