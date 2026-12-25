module Appointments
  # Each approved action has its own savepoint and durable completion marker.
  # A domain conflict is local to that action. SQL and audit failures escape
  # so that only a fresh channel query can replay the rolled-back receipt.
  class ServiceRefundRestoration < RefundRestoration
    def initialize(order, item)
      super
      @basis = item.fetch("review")
      @number = item.fetch("refund_no")
    end

    def apply!
      unless @item["channel_state"] == "SUCCESS" && @item["status"] == "succeeded" && @item["verified_at"] &&
          @item["attempted"] && @item["channel_refund_no"] && @order.service_refunds.include?(@item) &&
          @basis["user_id"] == @user.id && @basis["payment_no"] == @order.payment_no &&
          @basis["order_no"] == @order.order_no && @plan["amount_cents"] == @item["amount_cents"]
        raise Payments::InvalidResult
      end
      apply_redemption!
      restore("checkout") { checkout! }
      restore("grant") { recover! } if @basis.dig("grant", "id")
      if @basis.dig("level", "booked")
        restore("progress") { progress! }
        restore("level") { level! } if @item["applied"]["progress"]
      end
      restore("commission") { commission! }
    end

    private

    def verify_source!
      raise Marketing::Pending unless @order.status == @basis["status"] &&
        @order.taker_id == @basis["taker_id"] && @order.fulfillment.slice(*@basis["service"].keys) == @basis["service"] &&
        @item["responsibility"] == @basis["party"] && @order.user_id != @order.assignment["taker_user_id"]
    end

    def checkout!
      raise Marketing::Pending unless MarketingEvent.exists?(kind: "checkout", action: "settle", number: @order.order_no, user: @user)
      event = Marketing.run("checkout", "refund", user: @user, number: @number, active: false,
        original: @order.order_no, cents: @item.fetch("amount_cents")) do
        { result: { refunded: @item["amount_cents"] } }
      end
      { "event_id" => event.id }
    end

    def original_grant(facts)
      grant = PointOperation.find_by!(id: facts["id"], user: @user, number: @order.order_no, kind: "grant", source: "service")
      raise Points::Mismatch unless grant.amount == facts["issued"] && @order.checkout.dig("point_rules", "reward").to_i == facts["rate"]
      grant
    end

    def return_remark = "服务售后退款"

    def recover!
      facts = @basis.fetch("grant")
      grant = original_grant(facts)
      waived = @order.refund_items.excluding(@item).sum do |row|
        row["status"] == "succeeded" ? (row.dig("applied", "grant", "waived") || row["waived_points"]).to_i : 0
      end
      net = @order.paid - @order.refunded
      expected = PeizhenPoints.suggested_recovery(grant: grant, net_cents: net, rate: facts["rate"], waived: waived)
      amount = @plan.fetch("revoke_points")
      unless @plan["waived_points"] == [ expected - amount, 0 ].max &&
          amount + waived <= Points::Book.read(@user).recoverable(grant) && facts["expired"] == expired(grant)
        raise Points::Mismatch
      end
      if amount.positive?
        op = Points::Ledger.new(@user).revoke!(grant: grant, key: "refund:#{@number}:#{grant.id}", number: @number,
          amount: amount, remark: "#{return_remark}扣回赠分")
      end
      { "operation_id" => op&.id, "revoked" => amount, "waived" => @plan["waived_points"] }.compact
    end

    def expired(grant)
      book = Points::Book.read(@user)
      previous = book.operations.values.sum { |op| op.kind == "revoke" && op.reference_id == grant.id ? op.amount : 0 }
      grant.amount - book.recoverable(grant) - previous
    end

    def original_member_record
      MembershipRecord.lock.find_by!(user: @user, number: @order.order_no, kind: "service", state: "completed")
    end

    def progress!
      record = original_member_record
      amount = @item.fetch("amount_cents")
      raise Memberships::Conflict unless record.available == @order.paid - @order.refunded + amount
      PeizhenMemberships.request_refund!(buyer: @user, original: record.number, number: @number, cents: amount)
      PeizhenMemberships.resolve_refund!(buyer: @user, number: @number, outcome: "success", cents: amount)
      { "record_id" => record.refunds.find_by!(number: @number, state: "success").id, "cents" => amount }
    end

    def level!
      basis = @basis.fetch("level")
      account = Memberships::Account.read(@user)
      target = @plan.fetch("level")
      row = account.records.find_by!(id: @item.dig("applied", "progress", "record_id"), number: @number, state: "success")
      if row.data["resolution"] && !row.data["follow_up"]
        return { "level" => account.level["code"], "reviewer_id" => row.data.dig("resolution", "reviewer") }
      end
      raise Memberships::Conflict if basis["uncertain"] || account.revision != basis["revision"]
      if target != account.level["code"] || row.data["follow_up"]
        actor = Admin.find(@item.fetch("reviewer_id"))
        Memberships::Account.write(@user, actor: actor, action: :review) do |writer|
          proposal = writer.suggestion(row)
          keep = target == writer.level["code"]
          raise Memberships::Conflict unless row.data["follow_up"] && writer.revision == basis["revision"] &&
            (keep || (proposal["review"] && writer.rules.eligible(writer.progress)["rank"] < writer.level["rank"]))
          writer.review!(number: @number, expected: proposal, choice: keep ? "keep" : "manual",
            target: target, reason: "按#{return_remark}核准方案复核")
        end
      end
      { "level" => target }
    end

    def commission!
      facts = @basis.fetch("commission")
      decision = @plan.slice("commission_action", "commission_cents").merge("refunded_cents" => @order.refunded)
      amount = decision["commission_cents"]
      if @order.status == "pending_completion"
        raise Marketing::Pending if @order.details["commission"] || InvitationAccess.estimate(@order)&.fetch(:cents) != facts["estimate"]
        return decision
      end
      entry = @order.details["commission"]
      unless entry && @order.details["commission_payee_id"] == @order.assignment["taker_user_id"] &&
          entry["taker_id"] == @order.taker_id && entry["settle_at"] == facts["settle_at"] &&
          entry["cents"] == facts["original"] && entry["status"] == facts["status"]
        raise Marketing::Pending
      end
      if decision["commission_action"] == "retain"
        raise Marketing::Pending unless entry["status"].in?(%w[paused pending]) && amount.between?(0, entry["cents"])
        entry.merge!("cents" => amount, "status" => amount.zero? ? "void" : "pending")
      end
      decision
    end
  end
end
