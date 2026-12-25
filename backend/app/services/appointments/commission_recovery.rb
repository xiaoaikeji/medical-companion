module Appointments
  class CommissionRecovery
    ACTIONS = {
      "appointment.commission_proposed" => "提交佣金追回依据", "appointment.commission_approved" => "核准佣金追回",
      "appointment.commission_rejected" => "退回佣金追回提议", "appointment.commission_debited" => "系统扣回佣金",
      "appointment.commission_corrected" => "冲正误扣佣金"
    }.freeze

    def self.call(admin, id, row_id:, version:, action:, reference:, amount: nil, reason:, checked:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        access = Admins::UserAccess.new(actor)
        require_access!(access, action)
        parent = scope.appointments.find(id)
        rows = row_id == parent.id ? scope.appointments : scope.for_parents(parent.id)
        hint = rows.find_by!(id: row_id, user_id: parent.user_id, patient_id: parent.patient_id, app_id: parent.app_id)
        payee = hint.details["commission_payee_id"]
        accounts = Income.lock_accounts(hint.user_id, payee, order_ids: [ parent.id, hint.id ])
        parent.reload
        row = hint.reload
        unless accounts.key?(payee) && payee != row.user_id && row.details["commission_payee_id"] == payee &&
            parent.status == "completed" && parent.assignment["taker_user_id"] == payee && parent.taker_id == row.details.dig("commission", "taker_id") &&
            (row == parent || row.parent_order_id == parent.id) && row.user_id == parent.user_id && row.app_id == parent.app_id
          raise Patients::Denied
        end
        raise Patients::Denied if action != "proposed" && !access.commission_orders.exists?(row.id)
        raise Catalog::Error, "本单已变化，请刷新核对最新进度" unless row.lock_version == version
        raise Catalog::Error, "请逐项核对原始依据和金额" unless checked == "1"
        flow = new(parent, row, actor, accounts.fetch(payee))
        flow.record!(action, reference, amount, Change.note(reason))
      end
    end

    def self.require_access!(access, action)
      allowed = case action
      when "proposed" then access.coordinate_orders?
      when "approved", "rejected" then access.approve_recovery?
      when "corrected" then access.correct_recovery?
      end
      raise Patients::Denied unless allowed
    end
    private_class_method :require_access!, :new

    def initialize(parent, row, actor, user)
      @parent, @row, @actor = parent, row, actor
      @book = RecoveryBook.new(row)
      receipt = { fund_id: @book.receipt.id, amount_cents: @book.receipt.amount, order_no: parent.order_no }
      receipt[:segment_id] = row.id if row.supplement?
      unless Log.where(target_type: "Order", target_id: parent.id, category: "appointment", source: "system",
          action: "appointment.commission_paid", status: "success").where("details @> ?::jsonb", receipt.to_json).exists?
        raise Catalog::Error, "请核实原佣金到账凭据"
      end
      @evidence = RecoveryEvidence.new(row)
      @wallet = Income.new(row, user)
    end

    def record!(action, ref, amount, reason)
      @wallet.reconcile!
      @approved = @book.approved
      @event = { "action" => action, "actor_id" => @actor.id, "at" => Time.current.iso8601(6),
        "sequence" => @book.events.length + 1, "receipt_id" => @book.receipt.id }
      case action
      when "proposed" then propose!(ref, cents(amount))
      when "corrected" then correct!(ref, cents(amount))
      else
        raise Catalog::Error, "核准时请沿用已提交的金额" if amount.present?
        review!(ref, action == "approved")
      end
      @event["approved"] = @approved
      @event["note"] = RefundReview.note_cipher.encrypt_and_sign(reason, purpose: RecoveryBook.purpose(@row, @event))
      (@row.details["recovery_events"] ||= []) << @event
      @row.details["recovery_approved_cents"] = @approved
      @row.save!
      CommissionSettlement.audit!(@parent, @row, action, actor: @actor, sequence: @event["sequence"],
        amount_cents: @event["amount"], fund_id: @event["fund_id"], debit_id: @event["debit_id"])
      trigger = case action
      when "approved" then "approval:#{@row.id}:#{@event['sequence']}"
      when "corrected" then "correction:#{@event['fund_id']}"
      end
      # Correct the approval first. The new available credit can then
      # satisfy any remaining verified claims, in dispute order.
      entries = @wallet.collect!(trigger) if trigger
      { approved: @approved, deducted: entries&.find { |fund| fund.order_id == @row.id }&.amount.to_i.abs,
        pending: RecoveryBook.new(@row).pending }
    end

    private

    def propose!(ref, retain)
      source = @evidence.find!(ref)
      raise Catalog::Error, "请先处理待核准提议，已核准事项不能重复提交" if @book.proposal || @book.handled?(source)
      amount = @book.receipt.amount - retain - @approved
      raise Catalog::Error, "请核对应保留总额，本次没有可新增的追回金额" unless amount.positive?
      @event.merge!(source, "retain" => retain, "amount" => amount)
    end

    def review!(ref, approve)
      proposal = @book.proposal
      raise Catalog::Error, "请核对本笔待核准提议" unless proposal && proposal["sequence"].to_s == ref
      @event["proposal"] = proposal["sequence"]
      return unless approve

      facts = @evidence.find!(proposal["refund_no"])
      unless proposal.slice(*facts.keys) == facts && @book.receipt.amount - proposal["retain"] - @approved == proposal["amount"]
        raise Catalog::Error, "请退回后按最新争议依据和保留金额重新提交"
      end
      @event["amount"] = proposal.fetch("amount")
      @approved += @event["amount"]
    end

    def correct!(ref, amount)
      debit = @book.changes.find { |change| change.id.to_s == ref && change.kind == Fund::RECOVERY }
      raise Patients::Denied unless debit
      audit = Log.where(target_type: "Order", target_id: @parent.id, category: "appointment", source: "system", action: "appointment.commission_debited", status: "success")
        .where("details @> ?::jsonb", { fund_id: debit.id, amount_cents: -debit.amount }.to_json).take!
      number = "#{@row.id}.#{@event['sequence']}"
      fund = @wallet.correct!(@book, debit, amount, number)
      @approved -= amount
      @event.merge!("debit_id" => debit.id, "fund_id" => fund.id, "number" => number, "amount" => amount, "audit_id" => audit.id)
    end

    def cents(value)
      raise Catalog::Error, "请按元填写金额，最多两位小数" unless value.is_a?(String) && value.match?(/\A\d{1,12}(?:\.\d{1,2})?\z/)
      (BigDecimal(value) * 100).to_i
    end
  end
end
