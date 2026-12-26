module Appointments
  # Called under the account and related order locks. Changes are derived
  # from verified business records, never from an editable balance.
  class Income
    def self.lock_accounts(buyer, payee, order_ids:)
      ids = [ buyer ]
      ids << payee if payee.is_a?(Integer) && payee.between?(1, 2**63 - 1)
      accounts = User.where(id: ids).order(:id).lock.index_by(&:id)
      # Lock every involved original and segment in id order before the
      # caller reads its own order for update. Decisions share this order.
      if accounts.key?(payee)
        debts = recoveries(payee)
        order_ids = order_ids + debts.ids + debts.filter_map { |row| row.parent_order_id if row.supplement? }
      end
      Order.where(id: order_ids).order(:id).lock.load
      accounts
    end

    def self.recoveries(payee)
      credits = Fund.where(user_id: payee, kind: Fund::COMMISSION).select(:order_id)
      Order.where(id: credits).where("details->>'recovery_approved_cents' <> '0'").order(:id)
    end

    def initialize(row, user)
      @row, @user = row, user
    end

    def commission!
      entry = @row.details.fetch("commission")
      raise Catalog::Error, "请核实原单应得" unless entry["status"] == "pending" && @row.status == "completed" &&
        @row.details["commission_payee_id"] == @user.id
      credit!(Fund::COMMISSION, entry.fetch("cents"), "commission:#{@row.id}")
    end

    def compensation!
      claim = @row.compensation
      raise Catalog::Error, "请核实原单补偿" unless @row.status == "cancelled" && claim["status"] == "approved" &&
        claim["user_id"] == @user.id && @row.cancellation["taker_user_id"] == @user.id
      credit!(Fund::COMPENSATION, claim.fetch("amount_cents"), "compensation:#{@row.id}:#{@user.id}")
    end

    def spendable
      reconcile!
      @user.balance - allocations.values.sum { |parts| parts.values.sum }
    end

    def reserve!(application)
      raise Catalog::Error, "请核实提现申请" unless application.pending? && application.persisted? &&
        application.user_id == @user.id && !application.funds.exists?
      post!(nil, Fund::FREEZE, -application.amount, "freeze:#{application.id}", withdrawal: application)
    end

    def release!(application)
      raise Catalog::Error, "请核实提现冻结记录" unless application.released? && application.user_id == @user.id &&
        application.funds.where(kind: Fund::FREEZE, amount: -application.amount).exists?
      fund = post!(nil, Fund::RELEASE, application.amount, "release:#{application.id}", withdrawal: application)
      collect!("release:#{fund.id}")
      fund
    end

    def transfer!(application)
      unless application.paid? && application.user_id == @user.id &&
          application.funds.where(kind: Fund::FREEZE, amount: -application.amount).exists?
        raise Catalog::Error, "请核实提现打款和冻结记录"
      end
      post!(nil, Fund::TRANSFER, 0, "transfer:#{application.id}", withdrawal: application)
    end

    private def allocations
      books = self.class.recoveries(@user.id).map { |row| RecoveryBook.new(row) }
      remaining = @user.balance
      grouped = {}
      lots = books.flat_map do |book|
        book.lots.filter_map do |key, lot|
          next if lot[:left].zero?
          source = lot[:source]
          facts = RecoveryEvidence.new(book.row).find!(source["refund_no"])
          raise Catalog::Error, "追回原始争议依据已变化" unless facts == source.slice(*facts.keys)
          [ Time.iso8601(source["disputed_at"]), source["event_id"], book, key, lot[:left] ]
        end
      end
      lots.sort_by { |time, event_id, *| [ time, event_id ] }.each do |_, _, book, key, due|
        break if remaining.zero?
        taken = [ remaining, due ].min
        (grouped[book] ||= {})[key] = taken
        remaining -= taken
      end
      grouped
    end

    def collect!(trigger)
      reconcile!
      allocations.map do |book, parts|
        row = book.row
        fund = post!(row, Fund::RECOVERY, -parts.values.sum, "recovery:#{row.id}:#{trigger}", recovery_parts: parts)
        RecoveryBook.new(row)
        parent = row.supplement? ? Order.appointments.find(row.parent_order_id) : row
        CommissionSettlement.audit!(parent, row, "debited", amount_cents: -fund.amount, fund_id: fund.id)
        fund
      end
    end

    def correct!(book, debit, amount, number)
      unless book.row == @row && debit.order_id == @row.id && debit.user_id == @user.id && debit.kind == Fund::RECOVERY &&
          amount.positive? && amount <= book.correctable(debit)
        raise Catalog::Error, "更正金额不能超过原扣款未更正部分"
      end
      post!(@row, Fund::CORRECTION, amount, "correction:#{debit.id}:#{number}", original_fund_id: debit.id)
    end

    private def credit!(kind, amount, key)
      raise Catalog::Error, "请核实入账凭证" unless amount.is_a?(Integer) && amount.positive?
      fund = post!(@row, kind, amount, key)
      collect!("credit:#{fund.id}")
      fund
    end

    private def post!(row, kind, amount, key, withdrawal: nil, **links)
      frozen = kind == Fund::TRANSFER ? -withdrawal.amount : (withdrawal ? -amount : 0)
      raise Catalog::Error, "请在原单事务内核账" unless Order.current_transaction.open? && @user.balance + amount >= 0 && @user.frozen_balance + frozen >= 0
      reconcile!(transition: withdrawal)
      fund = Fund.create!(user: @user, order: row, withdrawal: withdrawal, kind: kind, amount: amount, frozen_change: frozen,
        balance: @user.balance + amount, frozen_balance: @user.frozen_balance + frozen, idempotency_key: key, **links)
      changed = User.where(id: @user.id, balance: @user.balance, frozen_balance: @user.frozen_balance)
        .update_all(balance: fund.balance, frozen_balance: fund.frozen_balance, updated_at: fund.created_at)
      raise Catalog::Error, "账号余额已变化" unless changed == 1
      @user.reload
      reconcile!
      fund
    end

    def reconcile!(transition: nil)
      Withdrawal.check_funds!(@user) unless transition
      history = Fund.where(user_id: @user.id)
      totals = history.pick(Arel.sql("COALESCE(SUM(amount), 0)"), Arel.sql("COALESCE(SUM(frozen_change), 0)"))
      last = history.order(id: :desc).pick(:balance, :frozen_balance) || [ 0, 0 ]
      return if totals == last && last == [ @user.balance, @user.frozen_balance ]

      raise Catalog::Error, "余额和资金明细不符，请先核账"
    end
  end
end
