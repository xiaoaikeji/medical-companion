module Appointments
  # Runs under PaymentReceiver's account and order locks, after Payments
  # verified the channel response. A receipt belongs to one original request.
  class RefundReceipt
    ISSUES = { "blocked" => "出款前复核未通过，请核实原单、核准权限和渠道配置", "unknown" => "尚未查到确定结果", "abnormal" => "渠道异常，待查账", "cash" => "实退现金待核实",
      "mismatch" => "退款凭据或金额不符", "closed" => "渠道受理结果待确认" }.freeze

    def self.kind = "cancellation"

    def self.receiver(order, number)
      return OvertimeRefundReceipt if order.supplement?
      order.service_refunds.any? { |item| item["refund_no"] == number } ? ServiceRefundReceipt : self
    end

    def self.orders = Order.appointments

    def self.flag(payment_no, number, issue)
      PaymentReceiver.locked(orders.where(payment_no: payment_no)) do |row|
        item = row.refund_items.find { |entry| entry["refund_no"] == number && entry["kind"] == kind }
        next unless item
        if !item["attempted"]
          next unless item["status"] == "approved" && issue.in?(%w[blocked mismatch])
          issue = "blocked"
        elsif issue == "blocked"
          next
        end
        next if issue == "unknown" && (item["status"] != "processing" || item["issue"].present?)
        next if item["issue"] == issue
        item["issue"] = issue
        row.save!
        if kind == "overtime"
          OvertimeRefundReceipt.record!(row, item, "refund_checked")
        elsif kind == "service"
          Completion.recheck!(row.id, review_only: true) if item["status"].in?(%w[succeeded failed])
          Log.record!(source: "system", category: "appointment", action: "appointment.refund_checked", target: row,
            details: { order_no: row.order_no, refund_no: number, kind: kind, issue: issue, cents: item["amount_cents"] })
        else
          Cancellation.audit!(row, nil, "refund_checked")
        end
      end
    end

    attr_reader :item

    def initialize(order, number)
      @order, @number = order, number
      @item = order.refund_items.find { |entry| entry.is_a?(Hash) && entry["refund_no"] == number && entry["kind"] == self.class.kind }
      raise Payments::InvalidResult unless @item && !order.supplement? && order.status == "cancelled" &&
        !order.fulfillment["started_at"] && !order.completed_at && order.payment_status == "paid" &&
        @item["payment_no"] == order.payment_no && @item["transaction_no"] == order.payment["transaction_no"] &&
        @item["amount_cents"] == @item.dig("approval", "actions", "amount_cents") && @item["reviewed_at"] &&
        @item.dig("suggestion", "basis", "user_id") == order.user_id &&
        @item.dig("suggestion", "basis", "app_id") == order.app_id &&
        @item.dig("suggestion", "basis", "payment_app_id") == order.payment["app_id"] &&
        @item.dig("suggestion", "basis", "payment_no") == order.payment_no &&
        @item.dig("suggestion", "basis", "order_no") == order.order_no &&
        @item.dig("suggestion", "basis", "paid_cents") == order.paid &&
        @item.dig("suggestion", "basis", "refund_no") == number
    end

    def context(execution)
      raise Payments::InvalidResult unless @item["attempted"] || execution == @number
      # A partial/legacy dispatch record cannot be interpreted as permission
      # to send again, even when a query cannot find the prior submission.
      check_unattempted! unless @item["attempted"]
      { "refund_no" => @number, "refund_cents" => @item["amount_cents"], "attempted" => @item["attempted"],
        "submitted_at" => @item["submitted_at"], "refund_id" => @item["channel_refund_no"],
        "payer_refund_cents" => @item["payer_refund_cents"] }.compact
    end

    def attempt!
      unless @item == @order.cancellation_request && @item["status"] == "approved" &&
          !@item["attempted"] && !@item["channel_refund_no"] && @item["issue"].in?([ nil, "blocked" ])
        raise Payments::InvalidResult
      end
      RefundReview.verify_approval!(@order)
      mark_attempt!
    end

    private def check_unattempted!
      prior = @item.values_at("attempted_at", "submitted_at", "channel_refund_no", "channel_state", "refunded_at", "verified_at", "payer_refund_cents")
      unless @item["issue"].in?([ nil, "blocked" ]) && prior.all?(&:nil?)
        # Keep the conflicting trace intact. A retry must not downgrade it
        # to an ordinary pre-dispatch block and become sendable.
        raise Payments::DeliveryError, "请先核实原退款执行记录"
      end
      unless @item["status"] == "approved" && @item["amount_cents"].is_a?(Integer) && @item["amount_cents"].positive? &&
          @order.payment["issue"].nil? && @order.paid == @order.payment["paid_cents"]
        raise Catalog::Error, "请先核实原收款及核准金额"
      end
    end

    private def mark_attempt!
      check_unattempted!
      @item.merge!("status" => "processing", "attempted" => true, "attempted_at" => Time.current.iso8601(6), "issue" => "unknown")
      persist!("refund_sent")
    end

    def apply!(result)
      raise Payments::InvalidResult unless @item["attempted"] && result[:refund_cents] == @item["amount_cents"]
      bind_receipt!(result.fetch(:refund_id))
      state = result.fetch(:state)
      cash = result[:payer_refund_cents]
      if @item["status"].in?(%w[succeeded failed])
        return true if state.in?(%w[PROCESSING ABNORMAL])
        raise Payments::InvalidResult unless state == @item["channel_state"]
      end
      return true if state == "PROCESSING" && @item["channel_state"].in?(%w[ABNORMAL CLOSED])
      verify_totals!
      @item["submitted_at"] ||= Time.current.iso8601(6)
      @item["channel_state"] = state
      @item["payer_refund_cents"] = cash unless cash.nil?
      @item.delete("issue")
      case state
      when "SUCCESS" then succeed!(result)
      when "CLOSED"
        if result[:acceptance_state]
          @item["issue"] = "closed"
        else
          raise Payments::InvalidResult if result[:refunded_at] || cash.to_i.positive?
          @item.merge!("status" => "failed", "failure_reason" => "原渠道已终止，未退款")
          @item["verified_at"] ||= Time.current.iso8601(6)
          summarize!
        end
      when "ABNORMAL" then @item["issue"] = "abnormal"
      when "PROCESSING" then nil
      else raise Payments::InvalidResult
      end
      event = @item["issue"] ? "refund_checked" : { "succeeded" => "refund_succeeded", "failed" => "refund_failed" }.fetch(@item["status"], "refund_pending")
      persist!(event)
    end

    private

    def verify_totals!
      total = 0
      @order.refund_items.each do |row|
        amount = row["amount_cents"]
        raise Payments::InvalidResult unless amount.is_a?(Integer) && amount.positive? && row["payment_no"] == @order.payment_no &&
          (!row["transaction_no"] || row["transaction_no"] == @order.payment["transaction_no"]) &&
          (CancellationRefund::OPEN + CancellationRefund::TERMINAL).include?(row["status"])
        total += amount if row["status"] == "succeeded"
        cash = row["payer_refund_cents"]
        raise Payments::InvalidResult unless cash.nil? || (cash.is_a?(Integer) && cash.between?(0, amount))
      end
      raise Payments::InvalidResult unless total == @order.refunded && @order.refund_items.pluck("refund_no").uniq.size == @order.refund_items.size
    end

    def bind_receipt!(reference)
      raise Payments::InvalidResult if @item["channel_refund_no"] && @item["channel_refund_no"] != reference
      merchant = @order.payment.fetch("mch_id")
      key = "wechat-refund:#{merchant}:#{reference}"
      Order.connection.execute(Order.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", key ]))
      # Check every attempt, including old transactions, not just the latest
      # cancellation in the current projection.
      duplicate = Order.where(<<~SQL.squish, merchant: merchant, id: @order.is_a?(Order) ? @order.id : -1, number: @number, reference: reference)
        EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(refund->'items','[]') ||
          COALESCE(details#>'{refund,items}','[]')) prior
        WHERE (orders.id <> :id OR prior->>'refund_no' IS DISTINCT FROM :number)
          AND (prior->>'refund_no' = :number OR
           (payment->>'mch_id' = :merchant AND COALESCE(prior->>'channel_refund_no',prior->>'refund_id') = :reference)))
      SQL
      other = [ PassPurchase, MembershipRecord ].any? do |model|
        rows = model.where(<<~SQL.squish, merchant: merchant, id: @order.is_a?(model) ? @order.id : -1, number: @number, reference: reference)
          EXISTS (SELECT 1 FROM jsonb_array_elements(refund->'items') prior
          WHERE (#{model.table_name}.id <> :id OR prior->>'refund_no' IS DISTINCT FROM :number)
            AND (prior->>'refund_no' = :number OR
             (payment->>'mch_id' = :merchant AND prior->>'channel_refund_no' = :reference)))
        SQL
        rows.exists?
      end
      raise Payments::InvalidResult if other || duplicate.exists? || @order.refund_items.count { |entry| entry["refund_no"] == @number } != 1
      @item["channel_refund_no"] = reference
    end

    def succeed!(result)
      first = @item["status"] != "succeeded"
      if (time = result[:refunded_at])
        stamp = time.floor(6).iso8601(6)
        raise Payments::InvalidResult if time < @order.paid_at.floor || (@item["refunded_at"] && Time.iso8601(@item["refunded_at"]) != time.floor(6))
        @item["refunded_at"] ||= stamp
      end
      @item["status"] = "succeeded"
      @item["verified_at"] ||= Time.current.iso8601(6)
      @item["issue"] = "cash" unless @item.key?("payer_refund_cents")
      summarize!
      restore! if first
    end

    def restore!
      RefundRestoration.new(@order, @item).apply!
    end

    def summarize!
      rows = @order.refund_items
      paid_back = rows.select { |row| row["status"] == "succeeded" }
      reserved = rows.select { |row| row["status"].in?(CancellationRefund::OPEN) }
      total = paid_back.sum { |row| row.fetch("amount_cents") }
      known_cash = paid_back.filter_map { |row| row["payer_refund_cents"] }.sum
      raise Payments::InvalidResult unless total + reserved.sum { |row| row.fetch("amount_cents") } <= @order.paid &&
        known_cash <= @order.paid && total >= @order.refunded
      @order.refunded = total
      @order.refund_status = if reserved.any?
        "processing"
      elsif total == @order.paid
        "full"
      elsif total.positive?
        "partial"
      else
        "none"
      end
    end

    def persist!(event)
      if @order.changed?
        @order.save!
        log = Log.record!(source: "system", category: "appointment", action: "appointment.#{event}", target: @order,
          details: { order_no: @order.order_no, version: @order.lock_version, cents: @item["amount_cents"],
            kind: @item["kind"], refund_no: @number,
            step: @item["status"], issue: @item["issue"], benefits: @item["follow_up"]&.keys }.compact)
        AppointmentRefundNoticeWorker.enqueue_after_commit(log)
      end
      true
    end
  end
end
