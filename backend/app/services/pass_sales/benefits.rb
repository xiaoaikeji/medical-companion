module PassSales
  class Benefits < Appointments::ServiceRefundBenefits
    # Include open card offsets in service and redemption reviews too. They
    # change the estimate, never the recorded count of completed appointments.
    def self.project_progress!(account, order, basis, amount, after, evidence)
      current = false
      PassPurchase.where(user_id: order.user_id).where("refund ? 'items'").order(:id).each do |sale|
        record = account.records.find_by(kind: "card", state: "completed", number: "card.#{sale.id}")
        next unless record
        current = true if sale == order
        booked = record.refunds.where.not(state: %w[failed rejected]).pluck(:number)
        reserved = sale.pending_refunds.sum do |item|
          next 0 if booked.include?(item["refund_no"])
          item["refund_no"] == basis["refund_no"] ? amount.to_i : item.fetch("amount_cents", 0)
        end
        raise Memberships::Conflict if reserved > record.available
        evidence["reserved"] += reserved
        after["amount"] -= reserved
      end
      current
    end

    def initialize(order, basis, defaults)
      super
      @settlement = @events.find_by!(kind: "plan", action: "settle", pass_purchase: order)
      record = MembershipRecord.find_by(user: order.user, number: "card.#{order.id}", kind: "card", state: "completed")
      if @settlement.result["membership"] || record
        unless Memberships.policy == PeizhenMemberships && @settlement.result["membership"] && record &&
            record.cents == order.paid && record.data["appid"] == order.app.appid && record.available == order.paid - order.refunded
          raise Catalog::Error, "请核实原购买账号的会员进度"
        end
      end
    end

    def project(changes, amount)
      actions = super
      if @order.paid.zero?
        raise Catalog::Error, "零实付没有会员进度可调整" if changes["level"]
        actions.delete("level")
        @defaults.delete("level")
        @basis.delete("level")
      end
      actions
    end

    private

    def original_spend(book)
      spend = book.operations.fetch(@settlement.result.fetch("spend"))
      raise Points::Mismatch unless spend.kind == "spend" && spend.source == "pass" && spend.number == @order.number &&
        spend.amount == @terms["points"] && spend.reference_id == @terms["hold_id"]
      spend
    end

    def reward_source
      grant = PointOperation.find_by(user: @order.user, number: "card.#{@order.id}", source: "pass", kind: "grant")
      raise Points::Mismatch unless grant&.id == @settlement.result["grant"]
      [ grant, @terms["reward"].to_i, @order.paid ]
    end
  end
end
