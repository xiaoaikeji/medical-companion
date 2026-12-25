module PassSales
  class Restoration < Appointments::ServiceRefundRestoration
    def apply!
      confirmed = @order.paid.zero? ? @item["kind"] == "pass_benefit" :
        @item["kind"] == "pass" && @item["channel_state"] == "SUCCESS" && @item["channel_refund_no"] && @item["attempted"]
      raise Payments::InvalidResult unless confirmed && @item["status"] == "succeeded" && @item["verified_at"] &&
        @order.refund_items.include?(@item) && @item["amount_cents"] == @plan["amount_cents"] && @basis["user_id"] == @user.id
      apply_redemption!
      restore("grant") { recover! } if @basis.dig("grant", "id")
      if @basis.dig("level", "booked")
        restore("progress") { progress! }
        restore("level") { level! } if @item["applied"]["progress"]
      end
    end

    private

    def return_remark = "购卡退款"

    def verify_source!
      raise Marketing::Pending unless @basis["party"] == @item["responsibility"] &&
        @order.number == @basis["order_no"] && @order.payment_no == @basis["payment_no"] &&
        @order.marketing_events.exists?(kind: "plan", user: @user, action: "settle", number: @order.number)
    end

    def original_grant(facts)
      grant = PointOperation.find_by!(user: @user, id: facts["id"], number: "card.#{@order.id}", source: "pass", kind: "grant")
      raise Points::Mismatch unless grant.amount == facts["issued"] && @order.snapshot["reward"] == facts["rate"]
      grant
    end

    def original_spend(facts)
      op = PointOperation.find_by!(user: @user, id: facts["spend_id"], source: "pass", number: @order.number, kind: "spend")
      raise Points::Mismatch unless op.amount == facts["spent"] && op.reference_id == @order.snapshot["hold_id"]
      op
    end

    def original_member_record
      MembershipRecord.lock.find_by!(user: @user, number: "card.#{@order.id}", kind: "card", state: "completed")
    end
  end
end
