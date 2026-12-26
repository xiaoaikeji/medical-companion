module Appointments
  # Runs inside the buyer, patient and original order transaction. A handoff
  # records the next step only. Dispatch owns invitations and acceptance.
  class Settlement
    HANDOFFS = { "notify" => "待通知指定人员", "dispatch" => "待平台派单", "time" => "待补服务时间",
      "review" => "安排有变，待客服核实" }.freeze

    def self.for(order) = order.supplement? ? OvertimePayment.new(order) : new(order)

    def initialize(order)
      @order, @terms = order, order.checkout
      @assignment = order.details.fetch("assignment")
      @person = order.coordination["taker_id"] || @assignment["requested_taker_id"]
      @at = order.scheduled_at
    end

    def check!
      raise Payments::Error, "请先确认本单费用" unless @terms && @order.priced? &&
        @terms.fetch("payable") == @order.payable && @terms.fetch("price") == @order.item.fetch("price") &&
        @terms.fetch("item") == @order.item.fetch("code")

      availability!
      benefits!
    end

    def cover!(ticket)
      unless ticket.is_a?(String) && @terms && @terms["fingerprint"] == Checkout.fingerprint(ticket)
        raise Patients::Denied
      end
      return @order if @order.payment_status == "covered"
      unless @order.status == "pending_settlement" && @order.payment_status == "unpaid" &&
          @order.payable.zero? && !@order.payment_no
        raise Payments::Error, "请核对原单结算方式"
      end

      check!
      now = Time.current.floor(6)
      finish!("covered", now, @order.payment.merge("covered_at" => now.iso8601(6)), next_step)
    end

    def paid!(payment, paid_at)
      benefits!
      handoff = begin
        availability!
        next_step
      rescue Catalog::Error, ActiveRecord::RecordNotFound, Intake::Invalid
        # Money already received is a fact even if the proposed worker was
        # disabled while the payer was in the cashier.
        "review"
      end
      finish!("paid", paid_at, payment, handoff)
    end

    def close!(payment)
      return @order if @order.payment_status == "closed"
      raise Payments::InvalidResult unless @order.status.in?(%w[pending_payment pending_settlement]) && @terms && @order.paid.zero? && !card?
      benefits!
      @order.update!(status: "cancelled", payment_status: "closed",
        payment: payment.merge("closed_at" => Time.current.iso8601(6), "trade_state" => "CLOSED"))
      Marketing::Checkout.settle!(user: @order.user, number: @order.order_no, outcome: "closed", cents: 0)
      if @assignment["hold"]
        Reservation.sync!(@order.id)
        @order.reload
      end
      PaymentReceiver.audit!(@order, "closed")
      Cancellation.finish!(@order)
      @order.reload
    end

    # A read under the original locks. No charge, hold or redemption here.
    def verify_settled!(at: @at, releasing: false, redeemed: false)
      order = @order
      unless Reservation.verify!(order.order_no, order.user_id, :paid) && order.checkout["payable"] == order.payable &&
          order.checkout["price"] == order.item["price"] && order.checkout["item"] == order.item["code"]
        raise Marketing::Pending
      end
      settled = if order.payment_status == "paid"
        order.payable.positive? && order.payment_no.present? && order.payment["transaction_no"].present? &&
          order.payment["paid_cents"] == order.paid && order.payment["paid_at"] && Time.iso8601(order.payment["paid_at"]) == order.paid_at
      else
        !order.payment_no && order.paid.zero? && order.payment["covered_at"].present?
      end
      raise Marketing::Pending unless settled
      return Redemption.held!(order) if card? && releasing
      if card? && redeemed
        entry = PassEntry.lock.find_by!(id: order.fulfillment.fetch("pass_entry_id"), user_id: order.user_id,
          kind: "use", state: "confirmed", number: order.order_no)
        unless MarketingEvent.exists?(pass_entry: entry, pass_card_id: entry.pass_card_id, user_id: order.user_id,
            number: order.order_no, kind: "plan", action: "use")
          raise Marketing::Pending
        end
        return Redemption.verify_use!(order, entry, "confirmed", Time.zone.iso8601(order.fulfillment.fetch("started_at")), existing: true)
      end
      return card!(at) if card?

      events = MarketingEvent.where(kind: "checkout", user_id: order.user_id, number: order.order_no)
      original = events.find_by(action: "confirm")
      unless original&.facts&.dig("order_id") == order.id && original.result.slice(*order.checkout.keys) == order.checkout &&
          events.find_by(action: "settle")&.result&.dig("paid") == true
        raise Marketing::Pending
      end
    rescue Marketing::Pending, ArgumentError, TypeError, KeyError, ActiveRecord::RecordNotFound
      raise Catalog::Error, "请先核实本单的收款和权益结清记录"
    end

    private

    def card? = @terms.fetch("choice") == "card"

    def next_step
      return "time" unless @at
      @person ? "notify" : "dispatch"
    end

    def availability!
      Pricing.lock_rules!
      raise Catalog::Error, "请核对原单账号或档案" unless @order.user.status == "active" && !@order.patient.deleted_at
      result = Matching.for_order(@order, @at, requested: @person, exclusive: true, redemption: card?)
      raise Catalog::Error, "当前时段无人可接" if @at && result.people.empty?
      return unless @person

      expected = @order.coordination["taker_user_id"] || @terms["worker_user_id"]
      if expected && result.people.first.user_id != expected
        raise Catalog::Error, "指定人员的账号已变化，请重新确认"
      end
      return unless @at && @order.payable.positive?

      hold = @assignment["hold"]
      unless hold && hold["status"] == "held" && Time.iso8601(hold.fetch("start_at")) == @at &&
          Time.iso8601(hold.fetch("end_at")) == @at + @order.item.fetch("duration").minutes
        raise Catalog::Error, "预约时段未保留，请重新核实"
      end
    end

    def benefits!
      return card! if card?

      event = MarketingEvent.find_by!(kind: "checkout", action: "confirm", user_id: @order.user_id, number: @order.order_no)
      unless event.facts["order_id"] == @order.id && event.result.slice(*@terms.keys) == @terms
        raise Marketing::Pending, "请核实本单优惠记录"
      end
      if (id = @terms["coupon_id"])
        Coupon.lock.find_by!(id: id, state: "held", user_id: @order.user_id, order_number: @order.order_no)
      end
      return unless @terms.fetch("points").positive?

      hold = Points::Book.read(@order.user).holds[event.result["hold_id"]]
      unless hold && hold.order_id == @order.id && hold.number == @order.order_no &&
          hold.amount == @terms["points"] && hold.allocation == @terms["allocations"]
        raise Marketing::Pending, "请核实本单冻结积分"
      end
    end

    def card!(at = @at)
      card = PassCard.lock.find_by!(holder_id: @order.user_id, id: @terms.fetch("card_id"))
      bucket, code = @terms.values_at("bucket", "item")
      card.pass_entries.lock.find_by!(number: @order.order_no, user_id: @order.user_id, kind: "use",
        state: "held", units: 1, bucket: bucket, item: code)
      unless at && card.pass_purchase.state == "paid" && !card.gifting? &&
          card.groups.fetch(bucket).fetch("items").include?(code) && card.remaining.fetch(bucket) >= 0 &&
          !card.refund_frozen? && !PeizhenPlans.eligibility(card, bucket, code, at)
        raise Marketing::Pending, "请核实次卡和本单占用次数"
      end
    end

    def finish!(status, time, payment, handoff)
      data = @order.details.deep_dup
      assignment = data.fetch("assignment")
      assignment["handoff"] = handoff
      Dispatch.queue(@order, assignment) unless @order.cancellation.present?
      if status == "covered" && handoff == "notify"
        assignment["hold"] = Reservation.hold(@at, @order.item.fetch("duration"))
      end
      @order.update!(status: "pending_confirmation", payment_status: status, payment: payment,
        paid: @order.payable, paid_at: (time if status == "paid"), details: data)
      unless card?
        Marketing::Checkout.settle!(user: @order.user, number: @order.order_no, outcome: "paid",
          cents: @order.paid, paid_at: time)
      end
      log = PaymentReceiver.audit!(@order, status)
      InvitationNotice.enqueue(log) if status == "paid"
      Cancellation.cancel_settled!(@order) if @order.cancellation.present?
      @order
    end
  end
end
