module Appointments
  # An operator must identify the specific initial after-sales request.
  # Same order or same applicant alone does not establish the relationship.
  class ComplaintLink
    def initialize(order, rows, task)
      @order, @rows, @task = order, rows, task
    end

    def choices
      @rows.flat_map do |row|
        next [] unless @task.item["row_ids"].include?(row.id)
        links = row.details.fetch("complaint_links", {})
        next [] if links.values.flatten.any? { |ref| ref["no"] == @task.item["no"] }
        refunds = row.supplement? ? row.overtime_refunds : row.service_refunds
        refunds.filter_map do |entry|
          no = entry["refund_no"]
          next if entry["previous_refund_no"] || entry["applicant_id"] != @order.user_id || entry["status"] == "rejected"
          next if row.details.fetch("recovery_events", []).any? { |e| e["first_no"] == no }
          next unless entry["requested_at"] && Time.iso8601(entry["requested_at"]) >= Time.iso8601(@task.item["submitted_at"])
          [ row, no ]
        end
      end
    end

    def link!(number)
      row, = choices.find { |_, no| no == number }
      raise Catalog::Error, "请核对同一事项的原始退款申请" unless row
      links = row.details["complaint_links"] ||= {}
      (links[number] ||= []) << @task.item.slice("no", "version")
    end

    def self.origin(row, source)
      refs = row.details.dig("complaint_links", source["first_no"])
      return source unless refs
      parent = row.supplement? ? Order.appointments.find_by!(id: row.parent_order_id, user_id: row.user_id, app_id: row.app_id) : row
      logs = Log.where(target_type: "Order", target_id: parent.id, status: "success", category: "appointment")
      earlier = refs.map do |ref|
        task = ComplaintCase.find!(parent, ref.fetch("no"))
        item = task.item
        event = task.history.fetch(ref.fetch("version") - 1)
        raise KeyError unless item["row_ids"].include?(row.id) && event["refund_no"] == source["first_no"] &&
          event["internal_note"].present? && ComplaintCase::STEPS.key?(event["step"])
        details = { complaint_no: ref["no"], order_no: parent.order_no }
        staff = logs.find_by!(id: event["event_id"], source: "admin", actor_type: "Admin", actor_id: event["actor_id"],
          action: "appointment.complaint_#{event['step']}")
        original = logs.find_by!(id: item["event_id"], source: "user", actor_type: "User", actor_id: row.user_id,
          action: "appointment.complaint_submitted")
        stamp = item.fetch("submitted_at")
        raise KeyError unless [ staff, original ].all? { |log| log.details.slice("complaint_no", "order_no") == details.stringify_keys } &&
          staff.details["version"] == event["version"] && original.created_at >= Time.iso8601(stamp) &&
          original.created_at <= staff.created_at && staff.created_at <= Time.current
        source.merge("complaint_no" => ref["no"], "event_id" => original.id, "disputed_at" => stamp)
      end
      (earlier << source).min_by { |s| [ Time.iso8601(s.fetch("disputed_at")), s.fetch("event_id") ] }
    rescue Patients::Denied, IndexError
      nil
    end
  end
end
