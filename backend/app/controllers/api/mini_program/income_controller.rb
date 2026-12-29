module Api
  module MiniProgram
    class IncomeController < BaseController
      include AccountPagination
      wrap_parameters false

      class InvalidRequest < StandardError; end
      class Unavailable < StandardError; end

      rescue_from Withdrawals::Wallet::VerificationUnavailable, with: :disabled
      rescue_from InvalidRequest do
        render_error(:bad_request, "invalid_income_request", "请核对查询和提现信息")
      end
      rescue_from Patients::Denied, ActiveRecord::RecordNotFound do
        with_current_user { head :not_found }
      end
      rescue_from Unavailable, Catalog::Error, ActiveRecord::StaleObjectError, ActiveRecord::Deadlocked,
        ActiveRecord::LockWaitTimeout, ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid,
        ActiveSupport::MessageEncryptor::InvalidMessage, ArgumentError, TypeError, KeyError, JSON::GeneratorError do
        render_error(:conflict, "income_unavailable", "请刷新并核对收支和提现记录")
      end

      def show
        empty_request!
        respond_for_owner do |user|
          ledger = ledger_for(user)
          available = ledger.spendable
          due = ::Appointments::Income.recoveries(user.id).sum { |row| ::Appointments::RecoveryBook.new(row).pending }
          raise Unavailable unless available == [ user.balance - due, 0 ].max
          result = uncredited(user).merge(balance: user.balance, frozen: user.frozen_balance, available: available, recovery_due: due)
          raise Unavailable unless result.values.all? { |n| amount?(n) }
          eligible = !!verifier && channels.any? && available >= settings["min_cents"] && available > settings["fee_cents"] &&
            applied(user) < settings["daily_limit"]
          result.merge(can_apply: eligible)
        end
      end

      def entries
        history(Fund, "收支明细") do |rows|
          numbers = Order.where(id: rows.filter_map(&:order_id)).pluck(:id, :order_no).to_h
          applications = Withdrawal.where(user_id: @user.id, id: rows.filter_map(&:withdrawal_id)).pluck(:id, :withdrawal_no).to_h
          rows.map { |row| entry(row, numbers, applications) }
        end
      end

      def withdrawals
        history(Withdrawal, "提现记录") { |rows| rows.map { |row| withdrawal_row(row) } }
      end

      def withdrawal
        empty_request!
        respond_for_owner do |user|
          ledger_for(user).reconcile!
          withdrawal_row(owned!(user))
        end
      end

      def cancel
        request_data = input!("version")
        version = request_data["version"]
        raise InvalidRequest unless amount?(version)
        respond_for_owner do |user, service|
          row = owned!(user)
          # A retry may only observe a completed withdrawal of this request.
          raise Unavailable unless row.withdrawn? || (row.pending? && row.lock_version == version)
          service.cancel!(row.withdrawal_no)
          raise Unavailable unless row.reload.withdrawn?
          withdrawal_row(row)
        end
      end

      def rules
        empty_request!
        respond_for_owner do |user|
          available = ledger_for(user).spendable
          terms = settings.slice("min_cents", "fee_cents", "daily_limit")
          raise Unavailable unless terms.values.all? { |v| amount?(v) } && amount?(available)
          terms.merge(available: available, applied: applied(user),
            channels: verifier ? channels : {})
        end
      end

      def preview
        values = input!("key", "amount", "channel", "account")
        raise InvalidRequest unless values["key"].is_a?(String) && values["key"].match?(/\A[a-zA-Z0-9_-]{1,128}\z/) &&
          amount?(values["amount"], 1) && Withdrawals::Rules::CHANNELS.key?(values["channel"])
        validate_account!(values["account"])
        return disabled unless verifier

        respond_for_owner do |_user, service|
          draft = service.preview(**values.symbolize_keys)
          fields = draft.slice("amount", "fee", "net", "channel", "account", "available", "ticket")
          raise Unavailable unless fields["amount"] == values["amount"] && fields["channel"] == values["channel"] &&
            amount?(fields["fee"]) && amount?(fields["available"]) && fields["available"] >= fields["amount"] &&
            amount?(fields["net"], 1) && fields["amount"] - fields["fee"] == fields["net"] &&
            masked?(fields["account"]) && fields["ticket"].is_a?(String) && fields["ticket"].present?
          fields
        end
      end

      def create
        values = input!("ticket", "account")
        validate_account!(values["account"])
        raise InvalidRequest unless values["ticket"].is_a?(String) && values["ticket"].bytesize.between?(1, 32_768)
        return disabled unless verifier

        respond_for_owner do |user, service|
          receipt = service.request!(ticket: values.fetch("ticket"), account: values.fetch("account"))
          withdrawal_row(Withdrawal.find_by!(user: user, withdrawal_no: receipt.fetch(:number)))
        end
      end

      private

      def process_action(...)
        key = "action_dispatch.parameter_filter"
        request.set_header(key, Array(request.get_header(key)) + [ /account|name|bank|ticket|key/i ])
        super
      end

      def verifier
        # Only a server-configured provider can confirm ownership. A login or
        # submitted name alone never grants the right to withdraw.
        provider = Rails.application.config.x.withdrawal_owner_verifier
        provider if provider.respond_to?(:verified?)
      end

      def disabled
        render_error(:unprocessable_content, "withdrawal_unavailable", "暂时无法核实本人收款账户")
      end

      def settings
        @settings ||= Withdrawals::Rules.read(Setting.lock("FOR SHARE").find_by(key: "withdrawal"))
      end

      def applied(user)
        Withdrawal.where(user: user, created_at: Time.current.in_time_zone("Asia/Shanghai").all_day).count
      end

      def channels
        settings.fetch("channels").filter_map { |key, value| [ key, value.fetch("required") ] if value["enabled"] }.to_h
      end

      def empty_request!
        raise InvalidRequest unless request.query_string.empty? && request.request_parameters.empty? && request.raw_post.to_s.empty?
      end

      def input!(*fields)
        raise InvalidRequest unless request.media_type == "application/json" && request.query_string.empty?
        values = JSON.parse(request.raw_post, allow_duplicate_key: false)
        raise InvalidRequest unless values.is_a?(Hash) && values.keys.sort == fields.sort
        values
      rescue JSON::ParserError
        raise InvalidRequest
      end

      def validate_account!(account)
        raise InvalidRequest unless account.is_a?(Hash) && (account.keys - Withdrawals::Rules::FIELDS.keys).empty? &&
          account.key?("account") && account.values.all? { |field| field.is_a?(String) && field.present? &&
            field == field.strip && field.bytesize <= 1024 && !field.match?(/[[:cntrl:]]/) }
      end

      def respond_for_owner
        session = Patients::Session.new(app: @app, token: session_token)
        encoded = session.transaction do |user, identity|
          raise Patients::Denied unless user.id == @user.id && identity.id == @identity.id
          service = Withdrawals::Wallet.new(session, verification: verifier)
          ActiveSupport::JSON.encode(yield(user, service))
        end
        raise Unavailable unless encoded
        render json: encoded
      end

      def owned!(user)
        number = request.path_parameters[:number]
        raise Patients::Denied unless number.is_a?(String) && Payments::NUMBER.match?(number)
        Withdrawal.find_by!(user: user, withdrawal_no: number)
      end

      def ledger_for(user)
        ::Appointments::Income.lock_accounts(user.id, user.id, order_ids: [])
        ::Appointments::Income.new(nil, user)
      end

      def history(model, label, &project)
        raise InvalidRequest unless request.query_string.split("&", -1).size == request.query_parameters.size
        owner = @user.id
        render_account_rows(label, project) do |before_id, limit|
          raise MiniProgramSession::Expired unless @user.id == owner
          ledger_for(@user).reconcile!
          rows = model.where(user: @user).order(id: :desc)
          rows = rows.where("id < ?", before_id) if before_id
          rows.limit(limit).to_a
        end
      end

      def uncredited(user)
        totals = { pending: 0, paused: 0, review_count: 0 }
        Order.where(status: "completed").where("details @> ?", { commission_payee_id: user.id }.to_json)
             .where("details -> 'commission' ->> 'status' IN (?)", ::Appointments::CommissionCheck::OPEN)
             .pluck(Arel.sql("details -> 'commission'")).each do |commission|
          key = commission["status"]
          if key == "review" || !amount?(commission["cents"])
            totals[:review_count] += 1
          else
            totals[key.to_sym] += commission.fetch("cents")
          end
        end
        totals
      end

      def amount?(value, min = 0) = value.is_a?(Integer) && value.between?(min, MAX_SAFE_INTEGER)
      def masked?(value) = value.is_a?(String) && value.match?(/\A••••(?: [^[:cntrl:]]{4})?\z/)

      def withdrawal_row(row)
        raise Unavailable unless amount?(row.id, 1) && amount?(row.lock_version) && Payments::NUMBER.match?(row.withdrawal_no) &&
          Withdrawal::STATES.key?(row.status) && amount?(row.amount, 1) && amount?(row.fee) && row.fee < row.amount &&
          row.details.is_a?(Hash) && row.details["account"].is_a?(Hash) && Withdrawals::Rules::CHANNELS.key?(row.channel)
        data = row.summary
        raise Unavailable unless masked?(data[:account]) && row.paid? == !data[:paid_at].nil? &&
          row.withdrawn? == !data[:withdrawn_at].nil? && row.status.in?([ 3, 4 ]) == data[:reason].present?
        data.merge(id: row.id, version: row.lock_version, status: row.status, created_at: row.created_at.utc.iso8601(3),
          paid_at: row.paid_at&.utc&.iso8601(3), withdrawn_at: (Time.iso8601(data[:withdrawn_at]).utc.iso8601(3) if row.withdrawn?))
      end

      def entry(row, orders, withdrawals)
        order = orders[row.order_id]
        withdrawal = withdrawals[row.withdrawal_id]
        raise Unavailable unless amount?(row.id, 1) && amount?(row.amount.abs) && amount?(row.frozen_change.abs) &&
          amount?(row.balance) && amount?(row.frozen_balance)
        if row.kind.in?([ Fund::FREEZE, Fund::RELEASE, Fund::TRANSFER ])
          raise Unavailable unless row.order_id.nil? && withdrawal && Payments::NUMBER.match?(withdrawal)
        else
          raise Unavailable unless row.withdrawal_id.nil? && order.is_a?(String) && order.match?(/\A[0-9]{12}\z/)
        end
        { id: row.id, kind: row.kind, amount: row.amount, frozen_change: row.frozen_change,
          balance: row.balance, frozen_balance: row.frozen_balance, order_number: order,
          withdrawal_number: withdrawal, created_at: row.created_at.utc.iso8601(3) }
      end
    end
  end
end
