class AccountCancellationCheck
  module Funds
    private

    def fund_summary
      data = %i[pending_cents paused_cents review_count balance_cents available_cents frozen_cents
        withdrawal_cents recovery_cents minimum_cents].index_with(nil)
      inspect_group(:funds_unknown) { data.merge!(commissions) }
      inspect_group(:funds_unknown) { data.merge!(wallet) }
      data
    end

    def commissions
      pending = paused = review = 0
      Order.where("details ->> 'commission_payee_id' = ?", @user.id.to_s).select(:id, :status, :details).find_each do |row|
        item = row.details["commission"]
        unless row.status == "completed" && row.details["commission_payee_id"] == @user.id &&
            item.is_a?(Hash) && Appointments::CommissionCheck::STATES.key?(item["status"])
          review += 1
          next
        end
        case item["status"]
        when "pending", "paused"
          if item["cents"].is_a?(Integer) && item["cents"].between?(0, MAX)
            if item["status"] == "pending"
              pending += item["cents"]
              issue(:commission_pending)
            else
              paused += item["cents"]
              issue(:commission_paused, :review)
            end
          else
            review += 1
          end
        when "review" then review += 1
        end
      end
      issue(:commission_review, :review, count: review)
      { pending_cents: amount!(pending), paused_cents: amount!(paused), review_count: review }
    end

    def wallet
      Appointments::Income.lock_accounts(@user.id, @user.id, order_ids: [])
      spendable = Appointments::Income.new(nil, @user).spendable
      due = Appointments::Income.recoveries(@user.id).sum { |order| Appointments::RecoveryBook.new(order).pending }
      raise Uncertain unless spendable == [ @user.balance - due, 0 ].max
      rules = Withdrawals::Rules.read(Setting.lock("FOR SHARE").find_by(key: "withdrawal"))
      minimum = amount!(rules["min_cents"])
      applications = Withdrawal.where(user_id: @user.id, status: [ 0, 1, 5 ])
      amount = applications.sum(:amount)
      raise Uncertain unless amount == @user.frozen_balance

      data = { balance_cents: @user.balance, available_cents: spendable, frozen_cents: @user.frozen_balance,
        withdrawal_cents: amount, recovery_cents: due, minimum_cents: minimum }
      data.each_value { |n| amount!(n) }
      if spendable.positive? && (spendable < minimum || spendable <= rules["fee_cents"])
        issue(:low_balance, :review)
      elsif @user.balance.positive?
        issue(:balance)
      end
      issue(:frozen) if @user.frozen_balance.positive?
      issue(:withdrawal_pending, count: applications.count)
      issue(:recovery_due, :review) if due.positive?
      data
    end
  end
end
