module Appointments
  class CommissionSettlement
    ACTIONS = CommissionRecovery::ACTIONS.merge("appointment.commission_paid" => "服务佣金到账", "appointment.commission_held" => "暂停服务佣金",
      "appointment.commission_review" => "复核未到账佣金").freeze
    private_class_method :new

    # One order ID, including a supplement's own ID. Never accept an amount,
    # account, date override, or scope from a job.
    def self.call(id)
      Order.uncached do
        Order.transaction(requires_new: true) do
          hint = Order.find(id)
          next :ineligible unless hint.status == "completed" && hint.details["commission"].is_a?(Hash)

          payee = hint.details["commission_payee_id"]
          parent_id = hint.supplement? ? hint.parent_order_id : hint.id
          accounts = Income.lock_accounts(hint.user_id, payee, order_ids: [ parent_id, hint.id ])
          parent = Order.appointments.lock.find(parent_id)
          row = hint.supplement? ? Order.for_parents(parent.id).lock.find(hint.id) : parent
          raise Catalog::Error, "请核对原单与收款账号" unless row.user_id == hint.user_id && payee == row.details["commission_payee_id"]
          new(parent, row, accounts[payee]).settle!
        end
      end
    end

    def self.audit!(parent, row, action, actor: nil, **changes)
      Log.record!(category: "appointment", source: actor ? "admin" : "system", actor: actor, target: parent,
        action: "appointment.commission_#{action}", details: changes.merge(order_no: parent.order_no,
          segment_id: (row.id if row.supplement?), number: (row.order_no if row.supplement?)).compact)
    end

    def initialize(parent, row, user)
      @parent, @row, @user = parent, row, user
      @entry = row.details.fetch("commission")
      @amount = @entry["cents"]
    end

    def settle!
      fund = Fund.find_by(order_id: @row.id, kind: Fund::COMMISSION)
      if fund || @entry["status"].in?(%w[paid settled])
        unless fund && @entry["status"].in?(%w[paid settled]) && fund.user_id == @user&.id && fund.amount == @amount
          raise Catalog::Error, "佣金与到账流水不符，请核账"
        end
        Income.new(@row, @user).reconcile!
        return :paid
      end
      return :void if @entry["status"] == "void"
      return :review unless CommissionCheck::OPEN.include?(@entry["status"])

      check = CommissionCheck.new(@parent, @row)
      check.verify_payment! if check.clear?
      if !@user || check.problems.any?
        return pause!(check.problems.first || "原收款账号待核实")
      end
      return pause! unless check.clear? && !check.needs_review?
      return pause!("应得为零，请核实是否作废") unless @amount.positive?
      return :waiting if Time.current < check.due

      fund = Income.new(@row, @user).commission!
      @entry["status"] = "paid"
      @row.details.delete("commission_issue")
      @row.save!
      self.class.audit!(@parent, @row, "paid", amount_cents: @amount, fund_id: fund.id)
      :paid
    end

    private

    def pause!(reason = nil)
      if @entry["status"] == "pending" || (reason && @row.details["commission_issue"] != reason)
        @row.details["commission_issue"] = reason if reason
        @entry["status"] = "paused"
        @row.save!
        self.class.audit!(@parent, @row, "held")
      end
      :paused
    end
  end
end
