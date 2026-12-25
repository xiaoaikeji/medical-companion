module Appointments
  # Original service receipts only. An application reserves capacity, never cash.
  class CancellationRefund
    OPEN = %w[requested approved processing unknown pending].freeze
    TERMINAL = %w[succeeded rejected failed].freeze
    REASONS = {
      "payment" => "请先核实原收款", "records" => "请核实退款明细与占用", "pending" => "先查清其他在途退款",
      "history" => "已有其他退款记录", "arrival" => "到场或签到记录待核实", "exception" => "履约或补偿情况待核实",
      "party" => "请核实取消责任", "source" => "非下单人主动全退", "evidence" => "到场、投诉或补偿依据不完整",
      "applied" => "已登记退款申请", "refunded" => "原实付已退清"
    }.freeze

    # An authoritative reader must independently cover events outside the order.
    # Missing integration is not evidence that nobody arrived or disputed.
    class_attribute :evidence_reader, instance_accessor: false
    def self.evidence_for(order) = evidence_reader&.call(order)

    # The previous receipt/refund handler can call this after resolving an
    # unknown outcome. Never take a payment number or an amount from a client.
    def self.resume!(id)
      PaymentReceiver.locked(Order.appointments.where(id: id)) do |order|
        raise Catalog::Error, "请核对原单取消记录" unless order.status == "cancelled" &&
          order.cancellation["closed_at"] && order.payment_status == "paid"
        next order.cancellation_request if order.cancellation_request
        item = new(order).register!
        if order.changed?
          order.save!
          Cancellation.audit!(order, nil, "refund_reserved")
        end
        item
      end
    end

    def initialize(order)
      @order, @case = order, order.cancellation
      @items = order.refund_items
    end

    def reapply!(actor)
      prior = @order.cancellation_request
      unless prior && prior["status"] == "failed" && prior["channel_state"] == "CLOSED" &&
          prior["verified_at"] && prior["failure_reason"] && !prior["issue"] && !prior["refunded_at"] &&
          prior["payer_refund_cents"].to_i.zero? && prior["attempted"] && prior["channel_refund_no"].present? &&
          valid_chain?(prior) && unique_number?(prior) && !reconcile
        raise Catalog::Error, "仅原渠道确认终止且未退款的申请可重新提交"
      end
      item = reserve!(previous: prior)
      item.merge!("previous_refund_no" => prior.fetch("refund_no"), "applicant_id" => actor.id)
      @order.save!
      Cancellation.audit!(@order, actor, "refund_reapplied")
    end

    def register!
      reserve!
    end

    private def reserve!(previous: nil)
      return if @order.paid.zero?
      raise Catalog::Error, "请核实原单取消依据" unless @order.status == "cancelled" && @case["closed_at"] && !@order.supplement?
      current = @order.cancellation_request
      return current if current && !previous

      @case.except!("reserved_elsewhere", "available_cents")
      issue = reconcile
      @case["route"] = issue || "applied"
      @case["reserved_elsewhere"] = @reserved if @available
      @case["available_cents"] = @available if @available
      return if issue

      reason = previous ? "history" : manual_reason
      item = { "kind" => "cancellation", "status" => "requested", "refund_no" => number!,
        "payment_no" => @order.payment_no, "transaction_no" => @order.payment.fetch("transaction_no"),
        "requested_at" => Time.current.iso8601(6), "reason" => @case.fetch("reason"),
        "amount_cents" => @available, "decision" => reason ? "manual" : "auto_service",
        "review_reason" => reason, "responsibility" => @case["party"] }.compact
      @order.refund = @order.refund.merge("items" => @items + [ item ])
      @order.refund_status = "processing"
      @order.cancellation_request
    end

    # Re-read under the payment locks. Never upgrades a manual application and
    # never authorizes a different transaction or sends a channel instruction.
    def self.recheck!(id, refund_no)
      PaymentReceiver.locked(Order.appointments.where(id: id)) do |order|
        item = order.refund_items.find { |r| r.is_a?(Hash) && r["refund_no"] == refund_no }
        raise Catalog::Error, "请核对原退款申请" unless item && item["kind"] == "cancellation" &&
          order.status == "cancelled" && item["status"].in?(%w[requested approved]) && !item["attempted"]
        next :manual unless item["decision"] == "auto_service"
        next :manual if item["status"] == "approved" && item.dig("approval", "method") != "auto_service"

        reason = new(order).execution_block(item)
        next :auto_service unless reason
        # An approved plan is immutable. The channel handoff must pause if
        # its final check fails, rather than replacing the approved terms.
        next :manual if item["status"] == "approved"
        item.merge!("decision" => "manual", "review_reason" => reason)
        order.save!
        Cancellation.audit!(order, nil, "manual_refund")
        :manual
      end
    end

    def review_basis!(item)
      issue = reconcile(item)
      raise Catalog::Error, REASONS.fetch(issue) if issue
      unless @order.refund_status == "processing" && valid_chain?(item) &&
          item["transaction_no"] == @order.payment["transaction_no"] && item["requested_at"].present? &&
          (!item.key?("requested_cents") || (item["requested_cents"].is_a?(Integer) && item["requested_cents"].positive?)) &&
          unique_number?(item)
        raise Catalog::Error, REASONS.fetch("records")
      end
      { "paid_cents" => @order.paid, "refunded_cents" => @order.refunded, "reserved_cents" => @reserved,
        "applied_cents" => item["amount_cents"], "requested_cents" => item["requested_cents"], "ceiling_cents" => @available }
    end

    def execution_block(item)
      issue = reconcile(item)
      return issue if issue
      return "records" unless @case["closed_at"] && @case["reason"] == item["reason"] &&
        @case["party"] == "user" && @case["basis"].present? && item["responsibility"] == "user" &&
        item["amount_cents"] == @available && item["payment_no"] == @order.payment_no &&
        item["transaction_no"] == @order.payment["transaction_no"] && @order.refund_status == "processing" &&
        unique_number?(item)

      Settlement.new(@order).verify_settled!
      manual_reason(item)
    rescue Catalog::Error
      "payment"
    end

    private

    def reconcile(current = nil)
      p = @order.payment
      return "payment" unless @order.payment_status == "paid" && !@order.payment_review? && !p["issue"] &&
        @order.payment_no && p["transaction_no"] && p["paid_cents"] == @order.paid && @order.paid == @order.payable &&
        p["paid_at"].is_a?(String) && Time.iso8601(p["paid_at"]) == @order.paid_at && p["channel"] == "wechat"
      return "records" unless @items.all? { |item| item.is_a?(Hash) }
      return "records" if @order.details.dig("refund", "items").present? || @items.pluck("refund_no").uniq.size != @items.size

      paid_back = 0
      @reserved = 0
      @items.each do |item|
        return "records" unless item["payment_no"] == @order.payment_no && item["refund_no"].to_s.match?(/\A\d{20}\z/) &&
          item["amount_cents"].is_a?(Integer) && item["amount_cents"].positive? && (OPEN + TERMINAL).include?(item["status"])
        return "records" if item["transaction_no"] && item["transaction_no"] != p["transaction_no"]
        next if item == current
        return "records" if item["issue"] || item["follow_up"].present?
        cash = item["payer_refund_cents"]
        return "records" unless cash.nil? || (cash.is_a?(Integer) && cash.between?(0, item["amount_cents"]))
        paid_back += item["amount_cents"] if item["status"] == "succeeded"
        @reserved += item["amount_cents"] if OPEN.include?(item["status"])
      end
      return "records" unless @order.refunded == paid_back && paid_back + @reserved <= @order.paid
      @available = @order.paid - paid_back - @reserved
      return "pending" if @reserved.positive?
      expected = if paid_back == @order.paid
        "full"
      elsif paid_back.positive?
        "partial"
      else
        "none"
      end
      return "records" unless current || @order.refund_status == expected
      "refunded" if @available.zero?
    rescue ArgumentError, TypeError
      "records"
    end

    def manual_reason(current = nil)
      return "source" unless @case["initiator_type"] == "user" && @case["initiator_id"] == @order.user_id &&
        Cancellation::REASONS.key?(@case["reason"]) && @case["closed_at"]
      return "history" unless @items.excluding(current).empty? && @order.refunded.zero?
      facts = @order.details
      return "arrival" if arrival_evidence?(facts)
      return "exception" if @case["exception"] || @order.completed_at || Cancellation.exception?(@order, @case["reason"]) ||
        %w[complaints compensation compensations risks disputes].any? { |key| facts[key].present? }
      evidence = self.class.evidence_for(@order)
      return "evidence" unless evidence.is_a?(Hash) && evidence[:order_id] == @order.id && evidence[:payment_no] == @order.payment_no &&
        evidence[:reference].present? && %i[not_arrived no_dispute no_complaint no_compensation no_pending_gift no_anomaly].all? { |key| evidence[key] == true }
      return "party" unless evidence[:party] == "user" && @case["party"].in?(current ? %w[user] : %w[user unknown])
      @case.merge!("party" => "user", "basis" => evidence[:reference]) unless current
      nil
    end

    def arrival_evidence?(facts)
      # A cancellation archives the current round, including a departure-only
      # report. An unrecognized report still requires manual review.
      history = Array(facts["arrival_history"])
      @order.fulfillment.except("departed_at").present? ||
        history.any? { |row| !row.is_a?(Hash) || row["departed_at"].blank? || row.except("departed_at", "archived_at").present? } ||
        Array(facts["fulfillment_events"]).any? { |event| !event.is_a?(Hash) || event["action"] != "departed" } ||
        %w[checkin arrived_at checked_in_at sign_in].any? { |k| facts[k] || @order.assignment[k] }
    end

    def valid_chain?(item)
      chain = @items.select { |row| row["kind"] == "cancellation" }
      chain.last == item && !chain.first["previous_refund_no"] && chain.each_cons(2).all? do |prior, other|
        prior["status"] == "failed" && prior["channel_state"] == "CLOSED" && !prior["issue"] &&
          prior["verified_at"] && prior["refund_no"] == other["previous_refund_no"] && other["decision"] == "manual"
      end
    end

    def unique_number?(item)
      Order.where("refund->'items' @> :key::jsonb OR details#>'{refund,items}' @> :key::jsonb",
        key: [ { refund_no: item["refund_no"] } ].to_json).count == 1
    end

    def number!
      5.times do
        number = Payments.generate_number
        Order.connection.execute(Order.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", "refund:#{number}" ]))
        used = Order.where("refund->'items' @> :key::jsonb OR details#>'{refund,items}' @> :key::jsonb",
          key: [ { refund_no: number } ].to_json)
        return number unless used.exists?
      end
      raise Catalog::Error, "退款编号冲突，请重试"
    end
  end
end
