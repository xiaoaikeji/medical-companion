module Appointments
  class OvertimeRefundCheck
    def initialize(parent, row, item)
      @parent, @row, @item = parent, row, item
      @basis, @plan = item.fetch("review"), item.dig("approval", "actions")
    end

    def verify!
      reviewer = Admin.find(@item.fetch("reviewer_id"))
      Admins::UserAccess.with_order_handler(reviewer) do |scope, actor|
        raise Patients::Denied unless scope.appointments.exists?(@parent.id) && scope.supplements.exists?(@row.id)
        balance = RefundBalance.new(@row)
        balance.verify_queue!(@item, @basis)
        unless balance.unique_number?(@item) && @item["responsibility"] == @basis["party"] &&
            RefundReview.note_for(@row, @item) != "核准理由待核实" &&
            UserApp.lock("FOR SHARE").find_by(id: @row.payment["identity_id"], user_id: @row.user_id, status: "active") &&
            App.wechat_mini_programs.lock("FOR SHARE").find_by(id: @row.payment["app_id"])&.accessible?
          raise Catalog::Error, "请核实付款账号、退款编号及审核依据"
        end
        quote = yield(projection, actor, inputs)
        latest = quote.basis
        facts = %w[parent_id taker_id service finding party]
        commission = %w[status paid rate]
        # A previous approved instruction can reduce the remaining cap.
        # Only accept the exact retained total already applied by that item.
        prior = @row.overtime_refunds.find do |r|
          r["status"] == "succeeded" && r.dig("applied", "commission", "refunded_cents") == @row.refunded
        end
        unless prior && @basis["prior"].any? { |r| r["status"] == "approved" && r["refund_no"] == prior["refund_no"] } &&
            prior.dig("applied", "commission", "commission_action") == "retain" &&
            prior.dig("applied", "commission", "commission_cents") == latest.dig("commission", "cap")
          commission << "cap"
        end
        commission << "settle_at" if @basis["commission"].key?("settle_at")
        unless latest.slice(*facts) == @basis.slice(*facts) && !latest["blocked"] &&
            latest.dig("cash", "proof") == @basis.dig("cash", "proof") &&
            latest.dig("cash", "usage") == @basis.dig("cash", "usage") &&
            latest.dig("cash", "ceiling_cents") >= @item.fetch("amount_cents") &&
            (latest["blocks"] - [ "refund" ]).empty? && quote.actions == @plan &&
            latest["commission"].slice(*commission) == @basis["commission"].slice(*commission)
          raise Catalog::Error, "本段履行、额度、争议或佣金依据已变化"
        end
      end
    rescue KeyError, TypeError, ActiveRecord::RecordNotFound
      raise Catalog::Error, "请核实本段申请、权限及原核准记录"
    end

    private

    # Replay the original request on an unsaved copy. Later approvals still
    # reserve cash, but cannot change which decision goes first.
    def projection
      copy = Order.find(@row.id)
      copy.overtime_refunds.each do |request|
        next unless request["status"] == "approved"
        request["status"] = "requested"
        request.delete("issue") if request["issue"] == "blocked"
        next unless request["refund_no"] == @item["refund_no"]
        request.except!("review", "approval", "review_note", "reviewer_id", "reviewed_at", "applied_cents", "responsibility")
        request["amount_cents"] = @item.fetch("applied_cents")
        raise Catalog::Error, "本段申请已变化" unless Checkout.fingerprint(request.to_json) == @basis["request"]
      end
      copy
    end

    def inputs
      edits = { "party" => @item.fetch("responsibility") }
      return edits if @basis.dig("cash", "usage") == "unused"
      edits["amount"] = "%d.%02d" % @item.fetch("amount_cents").divmod(100)
      if @plan["commission_cents"]
        edits["commission"] = "%d.%02d" % @plan["commission_cents"].divmod(100)
      elsif @basis.dig("commission", "cap") && !@basis.dig("commission", "paid")
        edits["pause_commission"] = "1"
      end
      edits
    end
  end
end
