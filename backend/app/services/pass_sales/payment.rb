module PassSales
  # A reservation acquires its own payment identity before JSAPI starts.
  # A historical "paid" flag can never enter this path.
  class Payment < Appointments::PaymentReceiver
    def self.locked(scope)
      PassPurchase.uncached do
        PassPurchase.transaction(requires_new: true) do
          id, buyer = scope.pick(:id, :user_id)
          raise Payments::DeliveryError, "找不到原购卡单" unless buyer
          holder = PassCard.where(pass_purchase_id: id).pick(:holder_id)
          Memberships::Rules.current(lock: true) if Memberships.enabled?
          User.where(id: [ buyer, holder ].compact).order(:id).lock.load
          card = PassCard.lock.find_by!(pass_purchase_id: id, holder_id: holder) if holder
          order = scope.lock.find_by!(id: id, user_id: buyer)
          if card
            order.association(:pass_card).target = card
            card.association(:pass_purchase).target = order
          end
          yield order
        end
      end
    end

    def self.with_payment(number)
      receiver = nil
      locked(PassPurchase.where(payment_no: number)) { |order| yield(receiver = new(order)) }
    rescue Payments::InvalidResult
      if receiver&.refund_number
        Receipt.flag(number, receiver.refund_number, "mismatch")
      else
        locked(PassPurchase.where(payment_no: number)) do |row|
          next if row.payment["transaction_no"] && row.payment["issue"].in?(%w[cash time late state])
          row.update!(payment: row.payment.merge("issue" => "invalid"))
        end
      end
      raise
    end

    def self.check_reference!(order, payment, reference)
      merchant = payment.fetch("mch_id")
      key = "wechat-transaction:#{merchant}:#{reference}"
      Order.connection.execute(Order.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", key ]))
      [ Order, PassPurchase, MembershipRecord ].each do |model|
        # The appointment unique index has its own conflict/late-payment handling.
        next if model == Order && order.is_a?(Order)
        rows = order.is_a?(model) ? model.where.not(id: order.id) : model
        raise Payments::InvalidResult if rows.exists?([ "payment->>'mch_id' = ? AND payment->>'transaction_no' = ?", merchant, reference ])
      end
    end

    def initialize(order, checkout: false, execution: nil)
      super(order, checkout: checkout, execution: execution, receipt_class: Receipt)
    end

    def payment_context
      @payment.merge("payment_no" => @order.payment_no, "amount_cents" => @order.snapshot.fetch("due"),
        "merchant_id" => @payment.fetch("mch_id"), "openid" => @payment.fetch("payer_id"),
        "transaction_id" => @payment["transaction_no"], "starts_at" => @order.created_at.iso8601(6),
        "expires_at" => @order.snapshot.fetch("payment_deadline"), "closed" => @order.state == "closed",
        "closing" => !@checkout || @payment["closing"] || @payment["issue"])
    end

    def save_checkout!(attributes)
      raise Payments::InvalidResult unless @checkout && @order.state == "reserved"
      @order.update!(payment: @payment.merge(attributes))
    end

    def mark_refund_attempted!(number)
      raise Payments::InvalidResult unless @execution && @execution == number
      Receipt.new(@order, number).attempt!
    end

    def settling?(order, outcome, cents, paid_at)
      @settlement == [ order.id, order.payment_no, outcome, cents, paid_at ]
    end

    def close_unsubmitted!
      raise Payments::InvalidResult unless @order.state == "reserved" && PurchasePaymentSweep.unsubmitted?(@order) &&
        Time.iso8601(@order.snapshot.fetch("payment_deadline")) <= Time.current
      @settlement = [ @order.id, @order.payment_no, "closed", 0, nil ]
      Marketing::Passes.settle!(purchase: @order, outcome: "closed", cents: 0, receiver: self)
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
      if @order.state == "closed"
        if paid && !@payment["transaction_no"]
          @order.update!(payment: receipt(result).merge("issue" => "late"))
        elsif paid
          verify_recorded_receipt!(result)
        end
        return true
      end
      if @order.state != "reserved"
        raise Payments::InvalidResult unless paid && @order.paid_at == stamp && @order.paid == amount
        return true
      end
      # A successful but disputed charge still owns the reservation. No
      # subsequent closure or revised timestamp can settle it automatically.
      if @payment["transaction_no"]
        raise Payments::InvalidResult unless paid
        verify_recorded_receipt!(result)
        return true
      end
      raise Payments::InvalidResult if !paid && @payment["issue"]
      if paid
        data = receipt(result)
        unless amount == @order.snapshot.fetch("due") && stamp.between?(@order.created_at, [ Time.current, Time.iso8601(@order.snapshot.fetch("payment_deadline")) ].min)
          @order.update!(payment: data.merge("issue" => amount == @order.snapshot["due"] ? "time" : "cash"))
          return true
        end
        # A payer may have since registered under a different account.
        # Record the verified charge on this order without transferring its
        # card or proceeding with benefits under a different binding.
        unless @order.user.status == "active" && UserApp.for_app(@order.app).lock("FOR SHARE NOWAIT").find_by(
            id: @payment["identity_id"], user_id: @order.user_id, openid: @payment["payer_id"], status: "active")
          @order.update!(payment: data.merge("issue" => "state"))
          return true
        end
      end
      outcome = paid ? "paid" : "closed"
      @settlement = [ @order.id, @order.payment_no, outcome, amount, stamp ]
      Marketing::Passes.settle!(purchase: @order, outcome: outcome, cents: amount, paid_at: stamp, receiver: self)
      @order.reload.update!(payment: data.merge("verified" => true, "trade_state" => "SUCCESS")) if paid
      true
    ensure
      @settlement = nil
    end

    private

    def verify_recorded_receipt!(result)
      prior = @payment.values_at("transaction_no", "paid_cents", "paid_at")
      current = [ result.fetch(:transaction_id), result.fetch(:paid_cents), result.fetch(:paid_at).floor(6).iso8601(6) ]
      raise Payments::InvalidResult unless prior == current
    end
  end
end
