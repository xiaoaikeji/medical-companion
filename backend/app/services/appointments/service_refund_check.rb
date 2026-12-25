module Appointments
  # Called inside mark_refund_attempted! under the original payment lock.
  # Reproject on a separate instance, never mutate the approved application.
  class ServiceRefundCheck
    def initialize(order, item)
      @order, @item = order, item
      @basis, @plan = item.fetch("review"), item.dig("approval", "actions")
    end

    def verify!
      reviewer = Admin.find(@item.fetch("reviewer_id"))
      Admins::UserAccess.with_order_handler(reviewer) do |scope, actor|
        raise Patients::Denied unless scope.exists?(@order.id)
        buyer = @order.user
        identity = UserApp.lock("FOR SHARE").find_by(id: @item["identity_id"], user_id: buyer.id, status: "active")
        origin = App.wechat_mini_programs.lock("FOR SHARE").find_by(id: @order.app_id)
        unless buyer.status == "active" && identity && origin&.accessible? &&
            App.wechat_mini_programs.lock("FOR SHARE").find_by(appid: identity.appid)&.accessible? &&
            UserApp.for_app(origin).lock("FOR SHARE").find_by(user_id: buyer.id, status: "active") &&
            @item["responsibility"] == @basis["party"] && RefundReview.note_for(@order, @item) != "核准理由待核实"
          raise Catalog::Error, "请核实申请账号及核准依据"
        end
        check_queue!
        row = Order.find(@order.id)
        replay_request(row)
        check_projection!(yield(row, actor, approved_inputs))
      end
    rescue KeyError, TypeError, ActiveRecord::RecordNotFound
      raise Catalog::Error, "请核实原申请、经办权限及核准记录"
    end

    private

    def check_queue!
      earlier = @basis.fetch("prior").select { |v| v["status"] == "approved" }.pluck("refund_no")
      waiting = @order.refund_items.excluding(@item).any? do |row|
        row["status"].in?(%w[unknown processing pending]) ||
          (earlier.include?(row["refund_no"]) && row["status"] == "approved")
      end
      raise Payments::Unavailable, "请先核实前笔退款结果" if waiting
      @basis["prior"].each do |fact|
        current = @order.refund_items.find { |r| r["refund_no"] == fact["refund_no"] }
        unless current && (fact["status"] == "requested" ||
            (fact["amount_cents"] == current["amount_cents"] &&
              (fact["status"] == current["status"] || (fact["status"] == "approved" && current["status"].in?(%w[failed succeeded])))))
          raise Catalog::Error, "先前的退款记录已变化"
        end
      end
    end

    def replay_request(row)
      request = row.service_refunds.find { |r| r["refund_no"] == @item["refund_no"] }
      request.except!("review", "approval", "review_note", "reviewer_id", "reviewed_at", "applied_cents", "responsibility", "issue")
      request.merge!("status" => "requested", "amount_cents" => @item.fetch("applied_cents"))
      raise Catalog::Error, "原申请已变化" unless Checkout.fingerprint(request.to_json) == @basis["request"]
      request["amount_cents"] = @item.fetch("amount_cents")
      row.service_refunds.each do |other|
        next unless other["status"] == "approved"
        # Later approvals may not consume this plan's reserved shares.
        other["status"] = "requested"
        other.delete("issue") if other["issue"] == "blocked"
      end
    end

    def approved_inputs
      input = @plan.slice("return_points", "coupon_action", "level").transform_values(&:to_s)
      input["revoke_points"] = @plan.fetch("revoke_points").to_s if @basis.dig("grant", "id")
      input.merge!("amount" => decimal(@item["amount_cents"]), "party" => @item.fetch("responsibility"))
      if @plan["commission_cents"]
        input["commission"] = decimal(@plan["commission_cents"])
      elsif @plan["commission_action"] == "review" && @basis.dig("commission", "cap") && !@basis.dig("commission", "paid")
        input["pause_commission"] = "1"
      end
      input
    end

    def decimal(cents) = "%d.%02d" % cents.divmod(100)

    # Previous disbursements may explain a different balance, but not
    # a different source or a new entitlement (e.g. now due on full refund).
    def verify_after_prior!(latest, defaults)
      keys = { "points" => %w[spend_id spent expired_point_days], "grant" => %w[id issued rate expired],
        "coupon" => %w[id expires_at expired reissue_days], "commission" => %w[settle_at paid] }
      keys.each do |kind, fields|
        unless latest[kind]&.slice(*fields) == @basis[kind]&.slice(*fields)
          raise Catalog::Error, "前笔处理后，原权益或佣金依据已变化"
        end
      end
      original = @basis.dig("suggestion", "actions")
      %w[return_points coupon_action revoke_points].each do |field|
        next if @plan[field] != original[field] || original[field] == defaults[field]
        raise Catalog::Error, "前笔处理后，退分、返券或赠分建议已变化"
      end
    end

    def check_projection!(quote)
      latest = quote.basis
      keys = %w[receipt status taker_id service interruption party blocks]
      keys << "service_proof" if @basis.key?("service_proof")
      unless latest.slice(*keys) == @basis.slice(*keys) && !latest["blocked"] && !latest["uncertain"] &&
          (latest["blocks"] - [ "refund" ]).empty? && latest.dig("cash", "ceiling_cents") >= @plan.fetch("amount_cents")
        raise Catalog::Error, "原收款、履约依据、异议或可退额度已变化"
      end
      prior_settled = @basis["prior"].any? { |row| row["status"] == "approved" }
      if prior_settled
        verify_after_prior!(latest, quote.suggestion.fetch("actions"))
      else
        keys = %w[points grant coupon commission]
        raise Catalog::Error, "积分、券或佣金已变化" unless latest.slice(*keys) == @basis.slice(*keys)
      end
      level = %w[revision code source metric threshold booked uncertain suggested]
      level << "before" unless prior_settled
      unless latest["level"]&.slice(*level) == @basis["level"]&.slice(*level)
        raise Catalog::Error, "会员资格或进度已变化"
      end
      # A previous success changes displayed balances. Monetary amounts,
      # source allocations, waivers and the decision must still match exactly.
      derived = %w[expected_points expected_balance]
      unless quote.actions.except(*derived) == @plan.except(*derived)
        raise Catalog::Error, "核准的权益或佣金方案已变化"
      end
    end
  end
end
