module MembershipFees
  class Payment < Appointments::PaymentReceiver
    def self.with_payment(number)
      receiver = nil
      Account.locked(MembershipRecord.fees.where(payment_no: number)) { |row, account| yield(receiver = new(row, account)) }
    rescue Payments::InvalidResult
      if receiver&.refund_number
        Receipt.flag(number, receiver.refund_number, "mismatch")
      else
        Account.locked(MembershipRecord.fees.where(payment_no: number)) do |row|
          next if row.payment["transaction_no"] && row.payment["issue"].in?(%w[cash time late])
          row.update!(payment: row.payment.merge("issue" => "invalid"))
        end
      end
      raise
    end

    def initialize(row, account, checkout: false, execution: nil)
      super(row, checkout: checkout, execution: execution, receipt_class: Receipt)
      @account = account
    end

    def payment_context
      @payment.merge("payment_no" => @order.payment_no, "amount_cents" => @order.cents,
        "merchant_id" => @payment.fetch("mch_id"), "openid" => @payment.fetch("payer_id"),
        "transaction_id" => @payment["transaction_no"], "starts_at" => @order.fee.fetch("confirmed_at"),
        "expires_at" => @order.expires_at.iso8601(6), "closed" => @order.state == "closed",
        "closing" => !@checkout || @payment["closing"] || @payment["issue"])
    end

    def save_checkout!(attributes)
      raise Payments::InvalidResult unless @checkout && @order.state == "paying"
      if attributes["prepay_attempt"]
        @account.check_credit!
        @account.prepare!(number: @order.number)
      end
      @order.update!(payment: @payment.merge(attributes))
    end

    def mark_refund_attempted!(number)
      raise Payments::InvalidResult unless @execution && @execution == number
      Receipt.new(@order, number).attempt!
    end

    def settling?(row, outcome, cents)
      @settlement == [ row.id, row.payment_no, outcome, cents ]
    end

    def close_unsubmitted!
      raise Payments::InvalidResult unless @order.state.in?(%w[created paying]) && @order.expires_at <= Time.current &&
        PurchasePaymentSweep.unsubmitted?(@order)
      @settlement = [ @order.id, @order.payment_no, "closed", 0 ]
      @account.settle!(number: @order.number, outcome: "closed", cents: 0, receiver: self)
    ensure
      @settlement = nil
    end

    def apply!(result)
      return super if result[:kind] == :refund
      raise Payments::InvalidResult unless result[:kind] == :payment && @payment["prepay_attempted"]
      state = result.fetch(:state)
      return true unless state.in?(%w[SUCCESS CLOSED REVOKED PAYERROR])
      paid = state == "SUCCESS"
      stamp = result[:paid_at].floor(6) if paid
      amount = paid ? result.fetch(:paid_cents) : 0
      if paid && @order.state == "closed" && @payment["transaction_no"]
        raise Payments::InvalidResult unless @payment["issue"] == "late" && Time.iso8601(@payment["paid_at"]) == stamp
        return true
      end
      if paid && @order.state == "closed"
        @order.update!(payment: receipt(result).merge("issue" => "late"))
        return true
      end
      unless @order.state == "paying"
        raise Payments::InvalidResult unless paid ? @order.paid_at == stamp && @order.paid == amount : @order.state == "closed"
        return true
      end
      # A later close or a revised success cannot replace an earlier
      # disputed charge or convert its timestamp into a valid payment.
      if @payment["transaction_no"]
        prior = @payment.values_at("transaction_no", "paid_cents", "paid_at")
        raise Payments::InvalidResult unless paid && prior == [ result[:transaction_id], amount, stamp.iso8601(6) ]
        return true
      end
      raise Payments::InvalidResult if !paid && @payment["issue"]
      if paid
        data = receipt(result)
        unless amount == @order.cents && stamp.between?(@order.created_at, [ Time.current, @order.expires_at ].min)
          @order.update!(payment: data.merge("issue" => amount == @order.cents ? "time" : "cash"))
          return true
        end
        # Reconciliation after deactivation or transfer must not even run
        # a free promotion on behalf of an unavailable original account.
        if @account.user.status == "active" && UserApp.for_app(@order.app).lock("FOR SHARE NOWAIT").find_by(
            id: @payment["identity_id"], user_id: @order.user_id, openid: @payment["payer_id"], status: "active")
          @account.promote!("fee:#{@order.id}:settled")
        end
      end
      outcome = paid ? "paid" : "closed"
      @settlement = [ @order.id, @order.payment_no, outcome, amount ]
      @account.settle!(number: @order.number, outcome: outcome, cents: amount, receiver: self)
      @order.reload
      if paid
        @order.fee["applied_at"] = Time.current.iso8601(6) if @order.active_purchase?
        @order.update!(payment: data.merge("verified" => true, "trade_state" => state), paid_at: stamp, paid: amount)
      end
      true
    ensure
      @settlement = nil
    end
  end
end
