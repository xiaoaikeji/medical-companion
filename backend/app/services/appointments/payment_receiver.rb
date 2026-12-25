module Appointments
  # Adapter for the shared Payments protocol. Only the authenticated checkout
  # path can start an attempt. Notifications and scheduled checks never sign in
  # as the buyer, and continue to work after an account is disabled.
  class PaymentReceiver
    ACTIONS = { "appointment.prepay" => "发起预约支付", "appointment.paid" => "确认预约收款",
      "appointment.covered" => "确认预约权益结清", "appointment.closed" => "关闭未付预约",
      "appointment.review" => "预约收款待核实", "appointment.resumed" => "核实预约未支付" }.freeze
    ISSUES = { "unknown" => "查款未决", "processing" => "微信支付中", "closing" => "关单待核实",
      "conflict" => "交易号重复，待对账", "cash" => "渠道实付与应付不符", "time" => "付款时间异常",
      "late" => "关单后收到付款记录", "invalid" => "原交易信息不符", "state" => "交易状态异常", "benefits" => "权益记录待核实" }.freeze
    MANUAL = %w[conflict cash time state late].freeze

    def self.audit!(order, event)
      if order.supplement? && event == "review"
        parent = Order.appointments.lock.find_by!(id: order.parent_order_id, user_id: order.user_id)
        return Overtime.record!(parent, "extra_review", row: order, note: ISSUES.fetch(order.payment["issue"]))
      end
      Completion.recheck!(order.id) if !order.supplement? && order.status.in?(%w[pending_completion completed])
      Log.record!(source: "system", category: "appointment", action: "appointment.#{event}", target: order,
        details: { order_no: order.order_no, payable: order.payable, paid: (order.paid unless order.payment["issue"]),
          result: order.payment_status, issue: order.payment["issue"], handoff: order.details.dig("assignment", "handoff") }.compact)
    end

    SEGMENT_NUMBER = <<~SQL.squish.freeze
      CASE WHEN orders.details->>'kind' = 'overtime' THEN
        (SELECT COUNT(*) FROM orders part WHERE part.details->>'kind' = 'overtime'
          AND part.details->>'parent_order_id' = orders.details->>'parent_order_id'
          AND part.user_id = orders.user_id AND part.app_id = orders.app_id AND part.id <= orders.id)
      END AS segment_number
    SQL

    # The public finance table remains read-only. Resolve access before the
    # union and keep the source explicit even when primary keys overlap.
    def self.finance_scope(access)
      appointments = access.orders.select("id, user_id, app_id, order_no, payment_no, payment, refund, paid, payable, refunded, details")
      purchases = PassPurchase.where(user_id: access.users.select(:id), app_id: access.apps.select(:id)).where.not(payment_no: nil)
        .select("id, user_id, app_id, number AS order_no, payment_no, payment, refund, paid, (snapshot->>'due')::bigint AS payable,
          refunded, jsonb_build_object('kind','pass') AS details")
      fees = MembershipRecord.fees.where(user_id: access.users.select(:id), app_id: access.apps.select(:id)).where.not(payment_no: nil)
        .select("id, user_id, app_id, number AS order_no, payment_no, payment, refund, paid, cents AS payable,
          refunded, jsonb_build_object('kind','fee') AS details")
      Order.unscoped.from("(#{appointments.to_sql} UNION ALL #{purchases.to_sql} UNION ALL #{fees.to_sql}) orders")
    end

    def self.financial_records(kind:, admin:)
      actor = Admin.find_by(id: admin.id, enabled: true)
      scope = actor&.view_financial_records? ? finance_scope(Admins::UserAccess.new(actor)) : Order.none
      if kind == "refunds"
        unless Order.column_names.include?("refund")
          return Order.none.select("id, order_no, payment_no, status, NULL::text AS refund_no, NULL::timestamp AS recorded_at")
        end
        return scope.joins("CROSS JOIN LATERAL jsonb_array_elements(orders.refund->'items') AS requests(item)")
          .where("item->>'payment_no' = orders.payment_no AND (
            (details->>'kind' IN ('pass','fee') AND item->>'kind' = details->>'kind' AND item->>'applicant_id' = user_id::text
              AND item->>'transaction_no' = payment->>'transaction_no') OR
            (COALESCE(details->>'kind','') NOT IN ('pass','fee','overtime') AND item->>'kind' IN ('cancellation', 'service')) OR
            (details->>'kind' = 'overtime' AND item->>'kind' = 'overtime' AND item->>'applicant_id' = orders.user_id::text
              AND item->>'transaction_no' = payment->>'transaction_no'))").select(<<~SQL.squish)
            details->>'parent_order_id' AS original_id, details->>'extra_minutes' AS extra_minutes, #{SEGMENT_NUMBER},
            (SELECT parent.order_no FROM orders parent WHERE parent.id::text = orders.details->>'parent_order_id'
              AND parent.user_id = orders.user_id AND parent.app_id = orders.app_id) AS original_number,
            details->>'kind' AS sale_kind, id, user_id, order_no, payment_no, payment->>'transaction_no' AS transaction_no, item->>'refund_no' AS refund_no,
            item->>'channel_refund_no' AS channel_refund_no, item->>'previous_refund_no' AS previous_refund_no,
            (item->>'refunded_at')::timestamptz AS refunded_at, (item->>'verified_at')::timestamptz AS verified_at,
            item->>'failure_reason' AS failure_reason, item->>'issue' AS refund_issue,
            item->'follow_up' <> '{}'::jsonb AS benefits_pending,
            (item->>'reviewed_at')::timestamptz AS reviewed_at, item->>'status' AS status, item->>'kind' AS request_kind,
            CASE item->>'kind' WHEN 'fee' THEN '会费退款' WHEN 'pass' THEN '购卡退款' WHEN 'overtime' THEN '加时退款' WHEN 'service' THEN '服务售后' ELSE '预约取消' END AS refund_kind,
            CASE WHEN item->>'kind' IN ('service', 'overtime', 'pass', 'fee') THEN (item->>'requested_cents')::bigint
              ELSE COALESCE(item#>>'{suggestion,basis,applied_cents}', item->>'amount_cents')::bigint END AS amount_cents,
            (item->>'amount_cents')::bigint AS reserved_cents, (item->>'suggested_cents')::bigint AS suggested_cents,
            (item#>>'{suggestion,basis,cash,ceiling_cents}')::bigint AS ceiling_cents,
            item#>>'{suggestion,basis,cash,reason}' AS estimate_reason, refunded AS refunded_total, paid AS payment_total,
            (item#>>'{approval,actions,amount_cents}')::bigint AS approved_cents, (item#>>'{approval,approved_at}')::timestamptz AS approved_at,
            CASE WHEN item->>'status' = 'succeeded' THEN (item->>'payer_refund_cents')::bigint END AS cash_cents,
            (item->>'requested_at')::timestamptz AS recorded_at, item->>'decision' AS decision
          SQL
      end
      scope.where.not(payment_no: nil).where("payment->>'transaction_no' IS NOT NULL").select(<<~SQL.squish)
        details->>'kind' AS sale_kind, id, user_id, order_no, payment_no, payment->>'transaction_no' AS transaction_no, payable AS amount_cents,
        (payment->>'paid_cents')::bigint AS cash_cents, (payment->>'paid_at')::timestamptz AS recorded_at,
        payment->>'issue' AS payment_issue, details->>'parent_order_id' AS original_id, details#>>'{cancellation,route}' AS cancel_route,
        (SELECT item->>'status' FROM jsonb_array_elements(orders.refund->'items') WITH ORDINALITY AS entries(item, pos)
          WHERE item->>'kind' = 'cancellation' ORDER BY pos DESC LIMIT 1) AS cancellation_status,
        (SELECT SUM((item->>'amount_cents')::bigint)::bigint FROM jsonb_array_elements(orders.refund->'items') item
          WHERE item->>'kind' = CASE WHEN details->>'kind' = 'overtime' THEN 'overtime' WHEN details->>'kind' IN ('pass','fee') THEN details->>'kind' ELSE 'service' END AND item->>'status' IN ('requested', 'approved', 'processing', 'unknown') AND item->>'payment_no' = orders.payment_no) AS service_reserved,
        (SELECT CASE WHEN item->>'issue' IS NOT NULL THEN 'verify' WHEN item->'follow_up' <> '{}'::jsonb THEN 'restore'
          ELSE item->>'status' END FROM jsonb_array_elements(orders.refund->'items') WITH ORDINALITY AS entries(item, pos)
          WHERE item->>'kind' = CASE WHEN details->>'kind' = 'overtime' THEN 'overtime' WHEN details->>'kind' IN ('pass','fee') THEN details->>'kind' ELSE 'service' END AND item->>'payment_no' = orders.payment_no
          ORDER BY CASE WHEN item->>'issue' IS NOT NULL THEN 0 WHEN item->'follow_up' <> '{}'::jsonb THEN 1
            WHEN item->>'status' IN ('processing','unknown') THEN 2 WHEN item->>'status' IN ('requested','approved') THEN 3
            ELSE 4 END, pos DESC LIMIT 1) AS service_state,
        (SELECT CASE WHEN COUNT(*) = COUNT(item->>'payer_refund_cents') THEN SUM((item->>'payer_refund_cents')::bigint)::bigint END
          FROM jsonb_array_elements(orders.refund->'items') item WHERE item->>'status' = 'succeeded') AS refunded_cash,
        refunded AS refunded_total, details->>'extra_minutes' AS extra_minutes, #{SEGMENT_NUMBER},
        (SELECT parent.order_no FROM orders parent WHERE parent.id::text = orders.details->>'parent_order_id'
          AND parent.user_id = orders.user_id AND parent.app_id = orders.app_id) AS original_number
      SQL
    end

    # All sources allocate inside their short local transaction. Skip a
    # candidate held by another writer, even before its row becomes visible.
    def self.reserve_payment_number!
      raise Payments::DeliveryError, "请在原单事务内生成付款号" unless Order.current_transaction.open?

      5.times do
        number = Payments.generate_number
        sql = Order.sanitize_sql_array([ "SELECT pg_try_advisory_xact_lock(hashtextextended(?, 0))", "payment:#{number}" ])
        next unless Order.connection.select_value(sql)
        return number unless [ Order, PassPurchase, MembershipRecord ].any? { |model| model.exists?(payment_no: number) }
      end
      raise Payments::Unavailable, "付款编号冲突，请重试"
    end

    def self.locked(scope)
      Order.uncached do
        Order.transaction(requires_new: true) do
          buyer, patient, parent = scope.pick(:user_id, :patient_id, Arel.sql("details->>'parent_order_id'"))
          raise Payments::DeliveryError, "找不到原支付单" unless buyer
          User.lock.find(buyer)
          Patient.lock.find_by!(user_id: buyer, id: patient)
          Order.appointments.lock.find_by!(id: parent, user_id: buyer, patient_id: patient) if parent
          yield scope.lock.find_by!(user_id: buyer, patient_id: patient)
        end
      end
    end

    def self.with_payment(number, session: nil, &block)
      fee = MembershipRecord.fees.exists?(payment_no: number)
      pass = PassPurchase.exists?(payment_no: number)
      if pass || fee
        raise Payments::InvalidResult if session || (pass && fee) || Order.exists?(payment_no: number)
        return (fee ? MembershipFees::Payment : PassSales::Payment).with_payment(number, &block)
      end
      with_order_payment(number, session: session, &block)
    end

    def self.with_order_payment(number, session:)
      scope = Order.where(payment_no: number)
      receiver = nil
      if session
        session.transaction do |user, identity|
          locked(scope.where(user: user)) { |order| yield new(order, checkout: true), order, identity }
        end
      else
        locked(scope) { |order| yield(receiver = new(order)) }
      end
    rescue ActiveRecord::RecordNotUnique => error
      raise unless error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == "unique_appointment_transaction"
      flag(number, "conflict")
      raise Payments::InvalidResult
    rescue Payments::InvalidResult
      if receiver&.refund_number
        receiver.flag_refund!(number)
      else
        flag(number, "invalid")
      end
      raise
    rescue Marketing::Error, Points::Error, ActiveRecord::RecordNotFound
      flag(number, "benefits")
      raise Payments::DeliveryError, "请核实原单和权益记录"
    end

    private_class_method :with_order_payment

    def self.flag(number, issue)
      locked(Order.where(payment_no: number)) do |order|
        next if MANUAL.include?(order.payment["issue"])
        if order.status == "pending_payment"
          # Local configuration errors before the first attempt cannot put money in flight.
          next if issue == "unknown" && order.payment["prepay_attempted"] == false
          new(order).review!(issue)
        elsif order.payment_status.in?(%w[paid closed]) && issue.in?(%w[conflict invalid])
          order.update!(payment: order.payment.merge("issue" => issue))
          PaymentReceiver.audit!(order, "review")
        end
      end
    end

    attr_reader :refund_number

    def initialize(order, checkout: false, execution: nil, receipt_class: nil)
      @receipt_class = receipt_class
      @execution = execution
      @order, @payment, @checkout = order, order.payment, checkout
    end

    def payment_context
      @payment.merge("payment_no" => @order.payment_no, "amount_cents" => @order.payable,
        "merchant_id" => @payment.fetch("mch_id"), "openid" => @payment.fetch("payer_id"),
        "transaction_id" => @payment["transaction_no"], "starts_at" => @order.checkout.fetch("confirmed_at"),
        "expires_at" => @order.expires_at.iso8601, "closed" => @order.payment_status == "closed",
        "closing" => !@checkout || @payment["closing"] || @order.payment_status == "paying")
    end

    def refund(number)
      @refund_number = number
      # For notices, the persisted application selects the receiver. Only
      # the explicit execution path can start a previously unattempted item.
      @receipt = (@receipt_class || RefundReceipt.receiver(@order, number)).new(@order, number)
      @receipt.context(@execution)
    end

    def flag_refund!(number)
      RefundReceipt.receiver(@order, @refund_number).flag(number, @refund_number, "mismatch")
    end

    def mark_refund_attempted!(number)
      raise Payments::DeliveryError unless @execution && @execution == number
      parent = @order.parent_order_id || @order.id
      # A submitted, unresolved sibling must be queried by its own number.
      group = Order.where(id: parent).or(Order.for_parents(parent))
      unresolved = group.where.not(id: @order.id).where(<<~SQL.squish)
        EXISTS (SELECT 1 FROM jsonb_array_elements(refund->'items') prior
          WHERE prior->>'status' IN ('processing','unknown','pending') OR prior->>'issue' = 'mismatch')
      SQL
      if unresolved.exists?
        raise Payments::Unavailable, "同一预约有退款未核清，请先查原笔"
      end
      @receipt_class.new(@order, number).attempt!
    end

    def save_checkout!(attributes)
      raise Payments::InvalidResult unless @checkout && @order.status == "pending_payment"
      if attributes["prepay_attempt"]
        Settlement.for(@order).check!
        raise Payments::Unavailable unless @order.payment_open?
        PaymentReceiver.audit!(@order, "prepay")
      end
      @payment = @payment.merge(attributes)
      if attributes["prepay_outcome"] == "unknown"
        review!("unknown")
      else
        @order.update!(payment: @payment)
      end
      true
    end

    def apply!(result)
      if result[:kind] == :refund
        raise Payments::InvalidResult unless @refund_number && @refund_number == result[:refund_no]
        return @receipt.apply!(result)
      end
      raise Payments::InvalidResult unless result[:kind] == :payment && @payment["prepay_attempted"]
      state = result.fetch(:state)
      if @order.payment_status == "paid"
        if state == "SUCCESS" && @order.paid_at != result[:paid_at].floor(6)
          raise Payments::InvalidResult
        end
        return true
      end
      if @order.payment_status == "closed"
        # Never recreate released resources, but keep a verified conflicting
        # receipt available for finance even if the close committed first.
        if state == "SUCCESS" && !@payment["transaction_no"]
          @order.update!(payment: receipt(result).merge("issue" => "late"))
          PaymentReceiver.audit!(@order, "review")
        end
        return true
      end
      raise Payments::InvalidResult unless @order.status == "pending_payment"
      if MANUAL.include?(@payment["issue"])
        raise Payments::InvalidResult if state == "SUCCESS" && (!@payment["transaction_no"] ||
          @payment["paid_at"] != result[:paid_at].floor(6).iso8601(6))
        return true
      end

      @payment = @payment.merge("trade_state" => state)
      case state
      when "SUCCESS" then receive_cash!(result)
      when "CLOSED"
        Settlement.for(@order).close!(@payment.except("issue", "closing"))
      when "NOTPAY"
        if @payment["closing"]
          review!("closing")
        else
          @payment["prepay_outcome"] = "in_flight_order_found" if @payment["prepay_outcome"] == "in_flight"
          @order.update!(payment_status: "unpaid", payment: @payment.except("issue"))
          PaymentReceiver.audit!(@order, "resumed") if @payment["issue"]
        end
      when "USERPAYING" then review!("processing")
      else review!("state")
      end
      true
    end

    def review!(issue)
      changed = @order.payment["issue"] != issue
      @order.update!(payment_status: "paying", payment: @payment.merge("issue" => issue))
      PaymentReceiver.audit!(@order, "review") if changed
    end

    private

    def receipt(result)
      PassSales::Payment.check_reference!(@order, @payment, result.fetch(:transaction_id))
      @payment.except("issue", "closing").merge("transaction_no" => result.fetch(:transaction_id),
        "paid_cents" => result.fetch(:paid_cents), "paid_at" => result.fetch(:paid_at).floor(6).iso8601(6))
    end

    def receive_cash!(result)
      time = result.fetch(:paid_at).floor(6)
      @payment = receipt(result)
      return review!("cash") unless result[:paid_cents] == @order.payable
      unless time.between?(Time.iso8601(@order.checkout.fetch("confirmed_at")).floor, [ @order.expires_at, Time.current ].min)
        return review!("time")
      end
      Settlement.for(@order).paid!(@payment, time)
    end
  end
end
