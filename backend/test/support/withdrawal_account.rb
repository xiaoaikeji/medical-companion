module WithdrawalAccount
  class OwnerCheck
    def initialize(user, account, channel: "bank")
      @user_id, @account, @channel = user.id, account.deep_dup, channel
    end

    def verified?(identity:, channel:, account:)
      identity.user_id == @user_id && channel == @channel && @account == account
    end
  end

  def bank_account
    { "account" => "6222999988881234", "name" => "虚构收款人" }
  end

  def withdrawal_service(session = @session)
    Withdrawals::Wallet.new(session, verification: OwnerCheck.new(@worker, bank_account))
  end

  def enable_withdrawals(fee: 0, limit: 1)
    rules = Setting.find_or_initialize_by(key: "withdrawal")
    rules.update!(settings: rules.settings.merge("fee_cents" => fee, "daily_limit" => limit,
      "channels" => { "bank" => { "enabled" => true, "required" => %w[account name] } }))
    rules
  end

  def apply_withdrawal(cents, key: SecureRandom.hex, session: @session)
    service = withdrawal_service(session)
    quote = service.preview(amount: cents, account: bank_account, channel: "bank", key: key)
    service.request!(ticket: quote.fetch("ticket"), account: bank_account)
  end
end
