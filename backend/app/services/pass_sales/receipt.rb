module PassSales
  class Receipt < Appointments::RefundReceipt
    def self.flag(payment_no, number, issue)
      Payment.locked(PassPurchase.where(payment_no: payment_no)) do |row|
        item = row.refund_items.find { |entry| entry["refund_no"] == number && entry["kind"] == "pass" }
        next unless item && item["approval"]
        issue = "blocked" unless item["attempted"]
        next if item["issue"] == issue || (issue == "unknown" && (item["status"] != "processing" || item["issue"]))
        item["issue"] = issue
        Request.save!(row, item, nil, "refund_checked")
      end
    end

    def initialize(order, number)
      @order, @number = order, number
      @item = order.refund_items.find { |r| r["refund_no"] == number && r["kind"] == "pass" }
      raise Payments::InvalidResult unless @item && order.payment["verified"] && order.paid == order.payment["paid_cents"] &&
        @item["payment_no"] == order.payment_no && @item["transaction_no"] == order.payment["transaction_no"] &&
        @item["applicant_id"] == order.user_id && @item["amount_cents"] == @item.dig("approval", "actions", "amount_cents") &&
        @item.dig("review", "order_no") == order.number && @item.dig("review", "user_id") == order.user_id
    end

    def attempt!
      raise Payments::InvalidResult unless @item["status"] == "approved" && !@item["attempted"] && !@item["channel_refund_no"]
      open = @order.pending_refunds
      if open.any? { |r| r["attempted"] } || open.find { |r| r["status"] == "approved" } != @item
        raise Payments::Unavailable, "请先核实前笔退款"
      end
      selected = @item.dig("review", "card", "counts")
      unless selected == @item.fetch("revoked_benefits").to_h { |r| [ r["key"], r["count"] ] }
        raise Payments::InvalidResult
      end
      Review.verify_approval!(@order, @item)
      mark_attempt!
    end

    def self.finish!(row, item)
      success = item["status"] == "succeeded"
      entries = row.pass_card.pass_entries.lock.where(id: item.fetch("entry_ids")).to_a
      unless entries.all? { |entry| entry.kind == "refund" && entry.state == "held" && entry.user_id == row.user_id } &&
          entries.to_h { |entry| [ entry.bucket, entry.units ] } == item["revoked_benefits"].to_h { |v| [ v["key"], v["count"] ] }
        raise Payments::InvalidResult
      end
      entries.each { |entry| entry.update!(state: success ? "confirmed" : "failed") }
      if success
        row.state = "retired" if item["card_action"] == "void"
        if row.refunded == row.paid
          raise Payments::InvalidResult unless row.state == "retired" && row.pass_card.reload.remaining.values.sum.zero?
          row.state = "refunded" if row.paid.positive? && PeizhenMarketing.restock?(row)
        end
        item["restocked"] = row.state == "refunded"
        Restoration.new(row, item).apply!
      elsif row.pending_refunds.empty?
        row.refund_status = row.refunded.positive? ? "partial" : "none"
      end
      item["resolved_at"] = Time.current.iso8601(6)
    end

    private

    def restore! = self.class.finish!(@order, @item)

    def persist!(event)
      self.class.finish!(@order, @item) if @item["status"] == "failed" && !@item["resolved_at"]
      Request.save!(@order, @item, nil, event) if @order.changed?
      true
    end
  end
end
