module Appointments
  # Overlay unsettled service requests on the existing membership ledger.
  # Only recorded progress can be reduced, even for a pending completion.
  class ServiceRefundLevel
    def initialize(order, basis, amount)
      @order, @basis, @amount = order, basis, amount
    end

    def project(defaults, actions, input)
      unless Memberships.enabled?
        raise Catalog::Error, "请核实会员服务" if input || @order.checkout["member"]
        return
      end
      Setting.lock("FOR SHARE").find_by(key: "membership")
      @account = Memberships::Account.read(@order.user)
      @rules = @account.rules
      level = @account.level
      source = @account.current["source"]
      before = @account.progress
      after = @account.progress(pending: true)
      current = totals(after)
      metric = @rules.basis
      eligible = @rules.eligible(after)
      uncertain = @evidence["missing"].positive? || (!current && @order.is_a?(Order) && @order.details.dig("benefits", "membership")) ||
        !source.in?(%w[basic paid auto gift manual])
      decline = after[metric] < before[metric] && source == "auto" && level[metric] &&
        after[metric] < level[metric] && eligible["rank"] < level["rank"]
      suggested = decline && !uncertain ? eligible : level
      choices = [ level ]
      if source != "paid" && !uncertain
        choices += [ @rules.basic ] + @rules.levels.select { |v| v["enabled"] && v["rank"] <= level["rank"] }
      end
      options = choices.to_h { |item| [ item["code"], item["name"] ] }
      raise Catalog::Error, "请核实当前会员资格和可选等级" if input && !options.key?(input)
      @basis["level"] = { "source" => source, "name" => level["name"], "code" => level["code"], "revision" => @account.revision,
        "metric" => metric, "before" => before, "after" => after, "threshold" => level[metric],
        "eligible" => eligible["name"], "suggested" => suggested["name"], "options" => options,
        "evidence" => @evidence, "booked" => current, "uncertain" => !!uncertain,
        "original_discount" => @order.checkout.dig("member", "discount") }
      defaults["level"] = suggested["code"]
      actions["level"] = input || defaults["level"]
    rescue Memberships::Error, KeyError, TypeError
      raise Catalog::Error, "请核实会员资格来源及原单进度"
    end

    def pass_projection(account)
      @account = account
      after = account.progress(pending: true)
      totals(after)
      [ after, @evidence ]
    end

    private

    def totals(after)
      @evidence = { "discount" => 0, "pending" => 0, "partial" => 0, "missing" => 0, "reserved" => 0, "orders" => [] }
      pending_uses = Order.appointments.where(user_id: @order.user_id).where.not(id: @order.is_a?(Order) ? @order.id : -1)
        .where("details#>>'{redemption,state}' = 'requested'").pluck(Arel.sql("details#>>'{fulfillment,pass_entry_id}'"))
      if pending_uses.any?
        rows = @account.records.where(kind: "redemption", state: "completed", number: pending_uses.map { |id| "use.#{id}" })
        @evidence["reserved_uses"] = rows.includes(:refunds).count { |use| use.refunds.none? { |r| r.state.in?(%w[success pending approved]) } }
        after["count"] -= @evidence["reserved_uses"]
      end
      records = @account.records.where(kind: "service", state: "completed").includes(:refunds).index_by(&:number)
      rows = Order.appointments.where(user_id: @order.user_id).where("refund->'items' IS NOT NULL OR checkout->>'choice' = 'member'")
        .select(:id, :order_no, :payment_no, :checkout, :refund, :paid, :refunded, :refund_status, :status).order(:id).index_by(&:order_no)
      acquisition = @account.latest&.id
      records.each_value do |record|
        row = rows[record.number]
        pending = record.refunds.select { |r| r.state.in?(%w[pending approved]) }
        refunds = record.refunds.index_by(&:number)
        net = record.cents - record.refunds.select { |r| r.state == "success" }.sum(&:cents)
        available = net - pending.sum(&:cents)
        cash = 0
        if row
          cash = row.refund_items.sum do |r|
            next 0 unless RefundBalance::OPEN.include?(r["status"]) && r["payment_no"] == row.payment_no
            next 0 if refunds.key?(r["refund_no"])
            r["refund_no"] == @basis["refund_no"] ? @amount.to_i : r.fetch("amount_cents")
          end
          # Older successes may predate the membership record. Deduct only
          # the difference between the two verified net amounts.
          gap = net - (row.paid - row.refunded)
          if gap.positive?
            @evidence["missing"] += 1
            cash += gap
          end
          raise Memberships::Error if gap.negative? || cash > available
          after["amount"] -= cash
          after["count"] -= 1 if available.positive? && cash == available
        end
        @evidence["reserved"] += pending.sum(&:cents) + cash
        snapshot = record.data["snapshot"]
        next unless snapshot && snapshot["acquisition"] == acquisition && snapshot["discount"].to_i.positive? && net.positive?
        if pending.any? || row&.refund_status == "processing"
          @evidence["pending"] += 1
        elsif net < record.cents
          @evidence["partial"] += 1
        else
          @evidence["discount"] += snapshot["discount"]
          @evidence["orders"] << record.number
        end
      end
      rows.each_value do |row|
        next if records.key?(row.order_no) || row.status == "cancelled" || row.checkout&.dig("choice") != "member"
        snapshot = row.checkout["member"]
        next unless snapshot && snapshot["acquisition"] == acquisition && snapshot["discount"].to_i.positive?
        @evidence["pending"] += 1
      end
      card = PassSales::Benefits.project_progress!(@account, @order, @basis, @amount, after, @evidence)
      @order.is_a?(PassPurchase) ? card : records.key?(@order.order_no)
    end
  end
end
