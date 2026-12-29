module Withdrawals
  # A session identifies the balance owner. Bank details are supplied per
  # application and still require human review before approval.
  class Wallet
    class VerificationUnavailable < StandardError; end

    def initialize(session, verification: Rails.application.config.x.withdrawal_owner_verifier)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      @session = session
      # An unset config.x key creates empty OrderedOptions, which also
      # responds to verified? through method_missing.
      @verification = verification unless verification.instance_of?(ActiveSupport::OrderedOptions) && verification.empty?
    end

    def supports?(channel)
      return channel == "bank" if @verification.nil?

      !@verification.is_a?(ActiveSupport::OrderedOptions) && @verification.respond_to?(:verified?)
    end

    def preview(key:, amount:, channel:, account:)
      raise Catalog::Error, "请核实申请标识" unless key.is_a?(String) && key.match?(/\A[a-zA-Z0-9_-]{1,128}\z/)
      locked do |user, identity, wallet|
        plan = quote(user, identity, wallet, amount, channel, account)
        payload = plan.merge("user" => user.id, "identity" => identity.id, "key" => Digest::SHA256.hexdigest(key),
          "account" => account)
        ticket = Withdrawal.cipher.encrypt_and_sign(payload, purpose: "withdrawal preview")
        plan.except("revision").merge("ticket" => ticket, "account" => Withdrawal.mask(account.fetch("account")))
      end
    end

    def request!(ticket:, account:)
      locked do |user, identity, wallet|
        draft = unpack(ticket)
        raise Patients::Denied unless draft["user"] == user.id
        raise VerificationUnavailable unless supports?(draft["channel"])
        raise Catalog::Error, "收款资料已变化，请重新确认" unless draft["account"] == account
        if (old = Withdrawal.lock.find_by(user_id: user.id, request_key: draft["key"]))
          unless old.amount == draft["amount"] && old.fee == draft["fee"] && old.channel == draft["channel"] && old.matches?(account)
            raise Catalog::Error, "申请标识已使用，请核对原提现单"
          end
          next old.summary
        end
        raise Patients::Denied unless draft["identity"] == identity.id
        plan = quote(user, identity, wallet, draft["amount"], draft["channel"], account)
        raise Catalog::Error, "余额、规则或申请次数已变化，请重新确认" unless draft.slice(*plan.keys) == plan
        wallet.collect!("withdrawal:#{user.id}:#{draft['key']}")
        raise Catalog::Error, "可用余额不足" unless user.balance >= plan["amount"]

        submitted_at = Time.current
        unless submitted_at.in_time_zone("Asia/Shanghai").to_date.iso8601 == draft["date"]
          raise Catalog::Error, "申请日期已变化，请重新确认"
        end
        row = create!(user, identity, draft, submitted_at)
        fund = wallet.reserve!(row)
        audit!("request", user, row, fund)
        row.summary
      end
    end

    def cancel!(number)
      locked do |user, _, wallet|
        row = owned(user, number)
        next row.summary if row.withdrawn?
        raise Catalog::Error, "仅待审核的提现可撤回" unless row.pending?
        row.update!(status: 6, details: row.details.merge("withdrawn_at" => Time.current.iso8601(6)))
        fund = wallet.release!(row)
        audit!("cancel", user, row, fund)
        row.summary
      end
    end

    def find(number)
      locked { |user, _, _| owned(user, number).summary }
    end

    private

    def locked(&block)
      @session.transaction do |user, identity|
        # Patients::Session already holds the only user lock needed.
        Appointments::Income.lock_accounts(user.id, user.id, order_ids: [])
        wallet = Appointments::Income.new(nil, user)
        wallet.reconcile!
        block.call(user, identity, wallet)
      end
    end

    def owned(user, number)
      raise Patients::Denied unless number.is_a?(String) && Payments::NUMBER.match?(number)
      Withdrawal.lock.find_by!(user: user, withdrawal_no: number)
    end

    def unpack(ticket)
      draft = Withdrawal.cipher.decrypt_and_verify(ticket, purpose: "withdrawal preview") if ticket.is_a?(String)
      raise Patients::Denied unless draft.is_a?(Hash)
      draft
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      raise Patients::Denied, "请重新核对提现申请", cause: nil
    end

    # Keep provider failures (which may contain private bank details) out
    # of HTTP responses and abort the transaction before any reservation.
    def verified_owner?(identity, channel, account)
      @verification.verified?(identity: identity, channel: channel, account: account.deep_dup).equal?(true)
    rescue StandardError
      raise VerificationUnavailable, "收款账户核验暂不可用", cause: nil
    end

    def quote(user, identity, wallet, amount, channel, account)
      raise VerificationUnavailable unless supports?(channel)
      record = Setting.lock("FOR SHARE").find_by(key: "withdrawal")
      rules = Rules.read(record)
      method = rules["channels"][channel]
      raise Catalog::Error, "请选择已开放的收款方式" unless method && method["enabled"]
      unless account.is_a?(Hash) && (account.keys - Rules.fields(channel).keys).empty? &&
          (method["required"] - account.keys).empty? &&
          account.values.all? { |v| v.is_a?(String) && v.valid_encoding? && v.present? && v == v.strip && v.bytesize <= 1024 && !v.match?(/[[:cntrl:]]/) }
        raise Catalog::Error, "请核实本人收款资料和必填项"
      end
      if @verification && !verified_owner?(identity, channel, account)
        raise Patients::Denied, "无法核实本人收款账户"
      end
      now = Time.current.in_time_zone("Asia/Shanghai")
      count = Withdrawal.where(user: user, created_at: now.all_day).count
      available = wallet.spendable
      fee = rules["fee_cents"]
      unless amount.is_a?(Integer) && amount.between?(1, Rules::MAX) && amount >= rules["min_cents"]
        raise Catalog::Error, "请核对申请金额和最低提现金额"
      end
      raise Catalog::Error, "手续费须低于申请金额" unless fee < amount
      raise Catalog::Error, "可用余额不足" if amount > available
      raise Catalog::Error, "已达当日申请上限" if count >= rules["daily_limit"]

      { "amount" => amount, "fee" => fee, "net" => amount - fee, "channel" => channel, "available" => available,
        "count" => count, "date" => now.to_date.iso8601, "revision" => Rules.version(record),
        "rules" => rules.except("channels").merge("required" => method["required"]) }
    end

    def create!(user, identity, draft, submitted_at)
      5.times do
        number = Payments.generate_number
        next if Withdrawal.exists?(withdrawal_no: number)
        row = Withdrawal.new(user: user, created_at: submitted_at, app_id: identity.app.id, request_key: draft["key"], withdrawal_no: number,
          amount: draft["amount"], fee: draft["fee"], details: { "account" => { "channel" => draft["channel"] },
            "identity_id" => identity.id, "rules" => draft["rules"], "revision" => draft["revision"] })
        row.seal!(draft["account"])
        begin
          Withdrawal.transaction(requires_new: true) { row.save! }
          return row
        rescue ActiveRecord::RecordNotUnique
          next if Withdrawal.exists?(withdrawal_no: number)
          raise
        end
      end
      raise Catalog::Error, "提现编号冲突，请重试"
    end

    def audit!(action, user, row, fund)
      Log.record!(category: "withdrawal", source: "user", action: "withdrawal.#{action}", actor: user, target: row,
        details: { number: row.withdrawal_no, amount_cents: row.amount, fund_id: fund.id, app_id: row.app_id })
    end
  end
end
