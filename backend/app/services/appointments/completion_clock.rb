module Appointments
  # Always read the underlying cases under the order locks. A cached list of
  # reasons is for display only. Opening a form never creates a case.
  class CompletionClock
    LABELS = { "interruption" => "中断待核实", "complaints" => "投诉处理中", "disputes" => "争议待处理", "risks" => "风险待处理",
      "refund" => "退款处理中", "receipt" => "收款待核实", "extra" => "加时待核实",
      "handover" => "交接待核实", "benefits" => "权益记录待核实" }.freeze

    def initialize(order, rows)
      @order, @rows, @data = order, rows, order.fulfillment
    end

    def start!(now)
      hours = Setting.lock("FOR SHARE").find_by!(key: "booking").settings.fetch("complete_hours", 24)
      raise Catalog::Error, "请核实自动完单时限" unless hours.is_a?(Integer) && hours.positive?
      @data.merge!("completion_hours" => hours, "completion_due_at" => (now + hours.hours).iso8601(6))
    end

    def sync!(now)
      return unless @order.status == "pending_completion"
      reasons = blockers
      old = @data.fetch("completion_blocks", [])
      return if reasons == old

      if reasons.any? && @data["completion_due_at"]
        deadline = Time.zone.iso8601(@data.delete("completion_due_at"))
        first = [ @first || now, Time.zone.iso8601(@data.fetch("ended_at")) ].max
        @data["completion_remaining_seconds"] = [ (deadline - first).ceil, 0 ].max
      elsif reasons.empty? && @data.key?("completion_remaining_seconds")
        @data["completion_due_at"] = (now + @data.delete("completion_remaining_seconds").seconds).iso8601(6)
      end
      @data["completion_blocks"] = reasons
      reasons.empty? ? "completion_resumed" : "completion_paused"
    end

    def blockers
      reasons = cases(@order)
      reasons << "interruption" if @data["termination"] && !@data.dig("termination", "result")
      reasons << "handover" if @order.assignment.dig("handover", "status") == "manual"
      @rows.each do |row|
        reasons.concat(cases(row))
        next if row.status == "cancelled"
        unless row.status == "pending_completion" && row.payment_status == "paid" &&
            row.details["extension_state"] != "review" && row.fulfillment["started_at"] && row.fulfillment["ended_at"] &&
            (!row.details["partial"] || row.details.dig("extra_review", "commission_cents"))
          reasons << "extra"
        end
      end
      reasons.uniq.sort
    end

    def cases(row)
      reasons = []
      reasons << "receipt" if row.payment_review?
      refunds = row.supplement? ? row.overtime_refunds : row.service_refunds
      reasons << "refund" if row.refund_status == "processing" || refunds.any? { |r| r["issue"] }
      reasons << (row.supplement? ? "extra" : "benefits") if refunds.any? { |r| r["follow_up"].present? }
      reasons << "handover" if row.supplement? && row.assignment.dig("handover", "status") == "manual"
      %w[complaints disputes risks refund].each do |kind|
        records = kind == "refund" ? row.details.dig("refund", "items") : row.details[kind]
        records = ComplaintCase.for_row(row) if kind == "complaints"
        if records.is_a?(Hash)
          records = records.key?("submitted_at") ? [ records ] : records.values
        end
        records = Array(records) + row.refund_items if kind == "refund"
        Array(records).each do |item|
          unless item.is_a?(Hash)
            reasons << kind
            next
          end
          next if item["closed_at"] || item["withdrawn_at"] || item["status"].in?(%w[withdrawn rejected success succeeded failed cancelled closed])
          next if kind == "refund" && !item["submitted_at"] && !item["status"].in?(CancellationRefund::OPEN)
          submitted = kind == "refund" && item["kind"].in?(%w[service overtime]) ? item["requested_at"] : item["submitted_at"]
          if submitted
            at = Time.zone.iso8601(submitted)
            @first = [ @first, at, Time.current ].compact.min
          end
          reasons << kind
        end
      end
      reasons
    end
  end
end
