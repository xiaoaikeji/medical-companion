module Appointments
  # Only called by the two verified order flows, after locking accounts and
  # the original order. Neither callers nor jobs can supply balance deltas.
  class Income
    def self.lock_accounts(buyer, payee)
      ids = [ buyer ]
      ids << payee if payee.is_a?(Integer) && payee.between?(1, 2**63 - 1)
      User.where(id: ids).order(:id).lock.index_by(&:id)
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

    private def credit!(kind, amount, key)
      raise Catalog::Error, "请核实入账凭证" unless Order.current_transaction.open? && amount.is_a?(Integer) && amount.positive?
      reconcile!
      fund = Fund.create!(user: @user, order: @row, kind: kind, amount: amount, frozen_change: 0,
        balance: @user.balance + amount, frozen_balance: @user.frozen_balance, idempotency_key: key)
      changed = User.where(id: @user.id, balance: @user.balance, frozen_balance: @user.frozen_balance)
        .update_all(balance: fund.balance, updated_at: fund.created_at)
      raise Catalog::Error, "账号余额已变化" unless changed == 1
      @user.reload
      reconcile!
      fund
    end

    def reconcile!
      history = Fund.where(user_id: @user.id)
      totals = history.pick(Arel.sql("COALESCE(SUM(amount), 0)"), Arel.sql("COALESCE(SUM(frozen_change), 0)"))
      last = history.order(id: :desc).pick(:balance, :frozen_balance) || [ 0, 0 ]
      return if totals == last && last == [ @user.balance, @user.frozen_balance ]

      raise Catalog::Error, "余额和资金明细不符，请先核账"
    end
  end
end
