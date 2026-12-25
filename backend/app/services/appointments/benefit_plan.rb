module Appointments
  # A completed covered appointment has no payment to reverse. Reuse only
  # the original redemption projection, never a cash or reward calculation.
  class BenefitPlan < ServiceRefundBenefits
    def plan(changes)
      verify_original!
      @held = @order.benefit_reviews.filter_map do |item|
        next unless item["status"] == "pending"
        plan = item.fetch("approval").fetch("actions").dup
        plan.except!("return_points", "credits", "discarded") if item.dig("applied", "points")
        plan.delete("coupon_action") if item.dig("applied", "coupon")
        plan
      end
      checkout_plan(changes)
    rescue KeyError, TypeError, ArgumentError, Marketing::Error, ActiveRecord::RecordNotFound
      raise Catalog::Error, "请核实原预约的下单来源、履约和权益结清记录"
    end

    private

    def verify_original!
      row = @order
      data = row.fulfillment
      unless row.status == "completed" && data["state"] == "completed" && row.completed_at && row.payment_status == "covered" &&
          row.paid == 0 && row.payable == 0 && !row.paid_at && !row.payment_no && !row.payment["issue"] && row.priced? &&
          row.payment.slice("channel", "transaction_no", "trade_state", "paid_cents", "paid_at", "closed_at").empty? &&
          row.refund_status == "none" && row.details.dig("refund", "items").blank? &&
          row.refunded == 0 && row.refund_items.empty? && row.cancellation.blank? && !row.supplement? &&
          !data["pass_entry_id"] && !@terms&.dig("card_id") && @terms&.dig("choice").in?(%w[coupon member none]) &&
          @terms.values_at("points", "price", "offset", "discount").all? { |n| n.is_a?(Integer) && n >= 0 } &&
          @terms["price"].positive? && @terms["price"] == @terms["offset"] + @terms["discount"] &&
          (@terms.fetch("points").positive? == @terms["offset"].positive?) &&
          (@terms["coupon_id"].present? == (@terms["choice"] == "coupon")) &&
          (@terms["points"].positive? || (@terms["coupon_id"] && @terms["discount"].positive?))
        raise Catalog::Error, "仅办理已完单、实付为零且实际使用了积分或券的原预约"
      end
      unless Marketing.checkout == PeizhenMarketing && (!@terms["coupon_id"] || Marketing.coupons == PeizhenMarketing) &&
          (@terms["points"].zero? || Points.policy == PeizhenPoints)
        raise Catalog::Error, "本单所用权益暂未启用，请先核实"
      end

      origin = App.lock("FOR SHARE").find(row.app_id)
      raise Patients::Denied unless row.source.slice("appid", "platform") == Order.origin_for(origin).slice("appid", "platform")
      PeizhenCheckout.verify!(row.user, origin)
      UserApp.for_app(origin).lock("FOR SHARE").find_by!(user_id: row.user_id, status: "active")
      Completion.verify_round!(row)
      Settlement.new(row).verify_settled!
      raise Marketing::Pending unless @events.exists?(kind: "checkout", action: "confirm", app_id: row.app_id)
      started = Time.iso8601(data.fetch("started_at"))
      ended = Time.iso8601(data.fetch("ended_at"))
      partial = data["completion_method"] == "partial" && data.dig("termination", "result") == "partial"
      normal = data["completion_method"].in?(%w[confirmed auto_completed]) && !data["termination"] && data["completion_submitted_at"] == data["ended_at"]
      settlement = @events.find_by!(kind: "checkout", action: "settle")
      unless (partial || normal) && row.taker&.user_id == row.assignment.fetch("taker_user_id") &&
          Time.iso8601(row.payment.fetch("covered_at")) <= started && started <= ended && ended <= row.completed_at &&
          row.completed_at <= Time.current && settlement.facts.values_at("outcome", "cents") == [ "paid", 0 ] &&
          row.details.fetch("fulfillment_events").any? { |e| e["action"].in?(%w[started assisted]) && e["attempt_no"] == data["attempt_no"] }
        raise Catalog::Error, "请先核实权益结清及原服务实际起止"
      end
    end

    def full_return? = true

    def held_returns(book, spend)
      forfeited = book.operations.values.select { |op| op.kind == "return" && op.reference_id == spend.id }.sum { |op| op.discarded.values.sum }
      @basis["batches"] = spend.entries.map do |entry|
        batch = book.batches.fetch(entry.source_id)
        { "entry" => entry.id, "source" => entry.source_id, "root" => batch.root_id, "spent" => -entry.points,
          "expiry" => batch.entry.expires_at&.iso8601(6), "extension" => book.extensions[batch.root_id.to_s],
          "expired" => !!batch.expired?(book.now), "processed" => book.returned[entry.id] }
      end
      @basis["discarded"] = forfeited
      @basis["returned"] = @basis["batches"].sum { |batch| batch["processed"] } - forfeited
      super
    end

    def allocation(book, spend, amount)
      # The default can include expired shares even when the chosen plan
      # leaves them untouched. Only the chosen allocation needs an expiry.
      @basis.delete("blocked")
      super
    rescue Points::Pending
      @basis["blocked"] = "原积分已过期，请核实用户或平台责任后重新试算"
      { "return_points" => amount }
    end

    def expired_coupon!
      @basis["blocked"] ||= "原券已过期，请核实责任后重新试算"
    end

    def coupon!(input)
      super
      row = Coupon.find(@terms["coupon_id"])
      settle = @events.find_by!(coupon: row, action: "settle", kind: "coupon")
      hold = @events.find_by!(coupon: row, action: "hold", kind: "coupon")
      raise Marketing::Pending unless row.expires_at.iso8601(6) == @terms["coupon_expires_at"] &&
        settle.facts["outcome"] == "paid" && hold.result["discount"] == @terms["discount"] &&
        @terms["discount"].positive?
      replacement = Coupon.find_by(replacement_for_id: row.id)
      raise Marketing::Pending if replacement && replacement.user_id != row.user_id
      @basis["coupon"].merge!("replaced" => replacement&.id, "reused" => row.order_number != @order.order_no,
        "state" => row.state, "revision" => Checkout.fingerprint([ row.order_number, row.snapshot ].to_json))
    end
  end
end
