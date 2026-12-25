module Appointments
  # Reuse checkout's original spend, batch order and coupon checks. Other
  # approved plans occupy shares but do not change the ledger or net payment.
  class ServiceRefundBenefits < RefundBenefits
    def project(changes, amount)
      @net = @order.paid - @order.refunded - amount.to_i
      @held = @order.refund_items.select { |r| r["refund_no"] != @basis["refund_no"] && r["status"].in?(%w[approved processing unknown]) }
      @settled = @order.refund_items.select { |r| r["status"] == "succeeded" }
      @basis["net"] = @net if amount
      redemption = changes.slice("return_points", "coupon_action")
      begin
        checkout_plan(redemption)
      rescue ResponsibilityRequired
        @basis["blocked"] = "原抵扣权益已过期，请核实责任后重新试算"
        @defaults.except!("return_points", "credits", "extension_roots", "credited_points", "discarded", "expected_points")
        @plan = @defaults.dup
      end
      @plan["amount_cents"] = amount
      reward(changes["revoke_points"])
      ServiceRefundLevel.new(@order, @basis, amount).project(@defaults, @plan, changes["level"])
      @plan
    rescue TypeError, KeyError, Points::Error, ActiveRecord::RecordNotFound
      raise Catalog::Error, "请核实本单积分来源、已用及在途份额"
    end

    private

    def full_return? = @net.zero?
    def actions(row) = row.dig("approval", "actions") || row

    def held_coupon?
      @held.any? { |row| actions(row)["coupon_action"].in?(%w[return reissue]) }
    end

    def held_returns(book, spend)
      # This book is a read-only replay, local to the estimate. Skip reserved
      # source entries, including already forfeited shares, in original order.
      @held.sum do |row|
        plan = actions(row)
        held = plan.fetch("return_points", 0)
        credits = plan.fetch("credits", {})
        skipped = plan.fetch("discarded", {})
        matched = spend.entries.sum do |entry|
          units = credits.fetch(entry.id.to_s, 0) + skipped.fetch(entry.id.to_s, 0)
          raise Points::Mismatch unless units.between?(0, -entry.points - book.returned[entry.id])
          book.returned[entry.id] += units
          units
        end
        raise Points::Mismatch unless matched == held
        held
      end.tap { |n| @basis["held_returns"] = n }
    end

    def reward_source
      event = @events.find_by(kind: "checkout", action: "complete")
      id = event&.result&.fetch("grant", nil)
      grant = PointOperation.find_by(user_id: @order.user_id, number: @order.order_no, kind: "grant", source: "service")
      raise Points::Mismatch unless grant&.id == id
      rate = @terms.dig("point_rules", "reward").to_i
      [ grant, rate, (event&.result&.fetch("net") if rate.positive?) ]
    end

    def reward(input)
      grant, rate, original_net = reward_source
      id = grant&.id
      unless grant
        raise Catalog::Error, "本单没有已发赠分" if input
        if rate.positive?
          raise Points::Mismatch if original_net && PeizhenPoints.reward(original_net, rate).positive?
          @basis["grant"] = { "issued" => 0, "rate" => rate, "retained" => PeizhenPoints.reward(@net, rate) }
          @defaults["revoke_points"] = @plan["revoke_points"] = 0
        end
        return
      end
      raise Points::Mismatch unless rate.positive? && grant.amount == PeizhenPoints.reward(original_net, rate)
      book = Points::Book.read(@order.user)
      waived = @settled.sum { |r| actions(r).fetch("waived_points", 0) }
      reserved = @held.sum { |r| actions(r).fetch("revoke_points", 0) + actions(r).fetch("waived_points", 0) }
      remaining = book.recoverable(grant) - waived - reserved
      raise Points::Mismatch if remaining.negative?
      expected = [ PeizhenPoints.suggested_recovery(grant: grant, net_cents: @net, rate: rate, waived: waived), remaining ].min
      if input && (!input.match?(/\A\d{1,12}\z/) || input.to_i > remaining)
        raise Catalog::Error, "扣回赠分应为 0 到 #{remaining} 之间的整数"
      end
      revoked = book.operations.values.sum { |operation| operation.kind == "revoke" && operation.reference_id == id ? operation.amount : 0 }
      @basis["grant"] = { "issued" => grant.amount, "id" => id, "rate" => rate, "balance" => book.net,
        "available" => book.available, "remaining" => remaining, "waived" => waived, "reserved" => reserved,
        "recovered" => revoked, "expired" => grant.amount - book.recoverable(grant) - revoked,
        "revision" => book.operations.keys.last, "retained" => PeizhenPoints.reward(@net, rate) }
      [ [ @defaults, expected ], [ @plan, input ? input.to_i : expected ] ].each do |plan, count|
        balance = book.net + plan["credited_points"].to_i - count
        plan.merge!("revoke_points" => count, "waived_points" => [ expected - count, 0 ].max,
          "expected_balance" => balance, "expected_points" => Points::Book.available(balance, book.held, 0))
      end
    end
  end
end
