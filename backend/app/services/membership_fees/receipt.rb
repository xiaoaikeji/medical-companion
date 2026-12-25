module MembershipFees
  class Receipt < Appointments::RefundReceipt
    def self.flag(payment_no, number, issue)
      Account.locked(MembershipRecord.fees.where(payment_no: payment_no)) do |row|
        item = row.refund_items.find { |r| r["refund_no"] == number && r["kind"] == "fee" }
        next unless item && item["approval"]
        issue = "blocked" unless item["attempted"]
        next if item["issue"] == issue || (issue == "unknown" && (item["status"] != "processing" || item["issue"]))
        item["issue"] = issue
        Request.save!(row, item, "refund_checked")
      end
    end

    def initialize(order, number)
      @order, @number = order, number
      @item = order.refund_items.find { |r| r["refund_no"] == number && r["kind"] == "fee" }
      raise Payments::InvalidResult unless @item && order.payment["verified"] && order.paid == order.payment["paid_cents"] &&
        @item["payment_no"] == order.payment_no && @item["transaction_no"] == order.payment["transaction_no"] &&
        @item["applicant_id"] == order.user_id && @item["amount_cents"] == @item.dig("approval", "actions", "amount_cents") &&
        @item.dig("review", "order_no") == order.number && @item.dig("review", "user_id") == order.user_id &&
        @item.dig("approval", "actions", "intent") == @item.dig("review", "intent")
    end

    def attempt!
      raise Payments::InvalidResult unless @item["status"] == "approved" && !@item["attempted"] && !@item["channel_refund_no"]
      raise Payments::Unavailable if @order.pending_refunds.any? { |r| r["attempted"] }
      Review.verify_approval!(@order, @item)
      mark_attempt!
    end

    def self.apply_level!(order, item, account)
      raise Catalog::Error, "请核实后续购买" if Plan.new(order, account).dependent?
      result = account.restore!(order, item)
      item["effect"] = result || account.current
      item["follow_up"] = {}
      account.record_fee!("refund", item, result)
    end

    private

    def restore!
      update_child!("success")
      Account.write(@order.user) do |account|
        begin
          Plan.verify_source!(@order)
          self.class.apply_level!(@order, @item, account)
        rescue Memberships::Conflict, Catalog::Error
          @item["follow_up"] = { "level" => "现金已退，原会员资格或关联单待复核" }
        end
      end
    end

    def update_child!(state)
      @order.refunds.lock.find_by!(user_id: @order.user_id, number: @number, state: "approved",
        cents: @item["amount_cents"]).update!(state: state)
      @item["resolved_at"] = Time.current.iso8601(6)
    end

    def persist!(event)
      update_child!("failed") if @item["status"] == "failed" && !@item["resolved_at"]
      Request.save!(@order, @item, event) if @order.changed?
      true
    end
  end
end
