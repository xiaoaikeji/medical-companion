require "test_helper"
require "active_record/testing/query_assertions"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service withdrawal_account].each { |name| require_relative "../support/#{name}" }

class MiniProgramIncomeTest < ActionDispatch::IntegrationTest
  include AppointmentService
  include WithdrawalAccount
  include ActiveRecord::Assertions::QueryAssertions

  setup do
    @operator = create_authorized_admin!(username: "wallet_ops", role: "operator")
    @service.update!(price: 30000)
    @values[:service_version] = @service.lock_version
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 0 })
    serving(cash: true)
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Appointments::Completion.confirm!(@a, @row.id, version: version)
    enable_withdrawals(fee: 200, limit: 5)
    @site = "/api/apps/wechat/#{@apps.last.appid}/"
    @auth = authorized(@worker, @apps.last)
    @previous_verifier = Rails.application.config.x.withdrawal_owner_verifier
    Rails.application.config.x.withdrawal_owner_verifier = nil
  end

  teardown do
    Rails.application.config.x.withdrawal_owner_verifier = @previous_verifier
  end

  test "unbound bank details require settled income, the original owner's preview and manual review" do
    assert_equal [ 24000, 0, 0, 0, 0, false ], read("income").values_at("pending", "paused", "balance", "frozen", "available", "can_apply")
    write("withdrawals/preview", draft, :conflict)
    settle
    assert_equal [ 0, 24000, 24000, true ], read("income").values_at("pending", "balance", "available", "can_apply")
    assert_equal({ "bank" => %w[account name] }, read("withdrawals/rules")["channels"])
    write("withdrawals/preview", draft.merge(account: bank_account.except("name")), :conflict)
    write("withdrawals/preview", draft.merge(user_id: @other.id), :bad_request)
    write("withdrawals/preview", draft.merge(account: bank_account.merge("verified" => "yes")), :bad_request)
    write("withdrawals", { ticket: "invalid", account: bank_account }, :not_found)
    quote = write("withdrawals/preview", draft)
    assert_equal [ "•••• 1234", 20000, 200, 19800 ], quote.values_at("account", "amount", "fee", "net")
    submit = { ticket: quote.fetch("ticket"), account: bank_account }
    other = authorized(@other, @apps.last)
    write("withdrawals", submit, :not_found, other)
    changed = bank_account.merge("account" => "6222000000001234")
    write("withdrawals", submit.merge(account: changed), :conflict)
    changed_quote = write("withdrawals/preview", draft.merge(account: changed))
    assert_equal 0, Withdrawal.count
    assert_equal [ 24000, 0 ], balances

    receipt = write("withdrawals", submit)
    assert_equal [ 0, "bank", "•••• 1234" ], receipt.values_at("status", "channel", "account")
    assert_equal receipt, write("withdrawals", submit)
    write("withdrawals", { ticket: changed_quote.fetch("ticket"), account: changed }, :conflict)
    @withdrawal = Withdrawal.sole
    assert_equal bank_account, @withdrawal.verified_destination
    assert_nil @withdrawal.reviewer_id
    assert_equal [ 4000, 20000 ], balances
    assert_equal [ 1, 2 ], Fund.order(:id).pluck(:kind)
    @taker.update_columns(user_id: @other.id)
    write("#{detail}/cancel", { version: receipt["version"] }, :not_found, other)
    transfer("approve")
    assert_equal 1, read(detail)["status"]
    assert_equal [ 4000, 20000 ], balances
    %w[start paid].each { |decision| transfer(decision) }
    assert_equal 2, read(detail)["status"]
    assert_equal [ 4000, 0 ], balances
    assert_equal [ 0, 0 ], @other.reload.values_at(:balance, :frozen_balance)
    assert_equal [ @worker.id ], Fund.distinct.pluck(:user_id)
  end

  test "the Rails unset option accepts a card alone when configured and never opens WeChat" do
    settle
    form = Withdrawals::Rules.current
    form.bank_fields = [ "account" ]
    form.wechat = "1"
    form.save!(@operator)
    Rails.application.config.x.withdrawal_owner_verifier = ActiveSupport::OrderedOptions.new
    assert_equal({ "bank" => [ "account" ] }, read("withdrawals/rules")["channels"])
    card = bank_account.slice("account")
    quote = write("withdrawals/preview", draft.merge(account: card))
    submit = { ticket: quote.fetch("ticket"), account: card }
    assert_equal 0, write("withdrawals", submit)["status"]
    @withdrawal = Withdrawal.sole
    assert_equal card, @withdrawal.verified_destination
    transfer("reject")
    assert_equal [ 24000, 0 ], balances
    assert_equal [ 3, 0, nil ], read(detail).values_at("status", "fee", "net")
    assert_equal 1, read("withdrawals/rules")["applied"]

    quote = write("withdrawals/preview", draft.merge(key: "second", account: card))
    form = Withdrawals::Rules.current
    form.bank = "0"
    form.save!(@operator)
    assert_equal false, read("income")["can_apply"]
    assert_equal({}, read("withdrawals/rules")["channels"])
    write("withdrawals", { ticket: quote.fetch("ticket"), account: card }, :conflict)
    write("withdrawals/preview", draft, :conflict)
    wx = draft.merge(channel: "wechat", key: "wx", account: { "account" => "test-destination-4499" })
    write("withdrawals/preview", wx, :unprocessable_content)
    Rails.application.config.x.withdrawal_owner_verifier = OwnerCheck.new(@worker, wx[:account], channel: "wechat")
    wx_quote = write("withdrawals/preview", wx)
    Rails.application.config.x.withdrawal_owner_verifier = nil
    write("withdrawals", { ticket: wx_quote.fetch("ticket"), account: wx[:account] }, :unprocessable_content)
    assert_equal 1, Withdrawal.count
    assert_equal [ 24000, 0 ], balances
  end

  test "a configured bank check must still accept on both preview and submission" do
    settle
    submit = { ticket: write("withdrawals/preview", draft).fetch("ticket"), account: bank_account }
    assert_no_difference [ "Withdrawal.count", "Fund.count" ] do
      [ false, nil, "yes" ].each do |result|
        provider = Object.new
        provider.define_singleton_method(:verified?) { |**| result }
        Rails.application.config.x.withdrawal_owner_verifier = provider
        write("withdrawals/preview", draft, :not_found)
        write("withdrawals", submit, :not_found)
      end
      [ Object.new, ActiveSupport::OrderedOptions.new.merge(verified?: true) ].each do |invalid|
        Rails.application.config.x.withdrawal_owner_verifier = invalid
        assert_equal({}, read("withdrawals/rules")["channels"])
        write("withdrawals/preview", draft, :unprocessable_content)
        write("withdrawals", submit, :unprocessable_content)
      end
      assert_equal [ 24000, 0 ], balances
    end
  end

  test "each bank request preserves its own card and withdrawals still count against the daily limit" do
    settle
    enable_withdrawals(fee: 200, limit: 2)
    cards = [ bank_account, bank_account.merge("account" => "6222000000001234") ]
    rows = cards.map.with_index do |card, index|
      preview = write("withdrawals/preview", draft.merge(key: "card-#{index}", amount: 10000, account: card))
      receipt = write("withdrawals", { ticket: preview["ticket"], account: card })
      Withdrawal.find_by!(withdrawal_no: receipt.fetch("number"))
    end
    assert_equal cards, rows.map { |row| row.reload.verified_destination }
    assert_equal [ 4000, 20000 ], balances
    @withdrawal = rows.first
    cancel = { version: @withdrawal.lock_version }
    assert_equal 6, write("#{detail}/cancel", cancel)["status"]
    assert_equal 6, write("#{detail}/cancel", cancel)["status"]
    assert_equal [ 14000, 10000 ], balances
    assert_equal [ 2, 1 ], rows.map { |row| row.funds.count }
    assert_equal false, read("income")["can_apply"]
    write("withdrawals/preview", draft.merge(key: "third", amount: 1000), :conflict)
    assert_equal 2, read("withdrawals/rules")["applied"]
  end

  test "failed account verification cannot disclose a destination, create a withdrawal or freeze funds" do
    settle
    verify_owner
    submit = { ticket: write("withdrawals/preview", draft).fetch("ticket"), account: bank_account }
    provider = Object.new
    provider.define_singleton_method(:verified?) { |account:, **| raise IOError, "timeout #{account.fetch('account')}" }
    Rails.application.config.x.withdrawal_owner_verifier = provider

    assert_no_difference [ "Withdrawal.count", "Fund.count" ] do
      [ [ "withdrawals/preview", draft ], [ "withdrawals", submit ] ].each do |path, parameters|
        error = write(path, parameters, :unprocessable_content)
        assert_equal "withdrawal_unavailable", error.fetch("code")
        assert_not_includes response.body, "timeout"
      end
      assert_equal [ 24000, 0 ], balances
      assert_equal 0, read("withdrawals/rules").fetch("applied")
    end
    verify_owner
    receipt = write("withdrawals", submit)
    assert_equal receipt, write("withdrawals", submit)
    assert_equal [ 4000, 20000 ], balances
    assert_equal 1, Withdrawal.count
  end

  test "paused or unverified amounts stay out of the ledger" do
    data = @row.reload.details.deep_dup
    data["commission"]["status"] = "paused"
    @row.update_columns(details: data)
    assert_equal [ 0, 24000, 0, 0 ], read("income").values_at("pending", "paused", "review_count", "available")
    data["commission"]["status"] = "review"
    @row.update_columns(details: data)
    assert_equal [ 0, 0, 1, 0 ], read("income").values_at("pending", "paused", "review_count", "available")
  end

  test "only the owner may read a reconciled statement across their own apps, no side effects or full account" do
    reserve
    auth = authorized(@worker, @apps.first)
    other = authorized(@other, @apps.last)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      assert_equal [ 4000, 20000, 4000 ], read("income").values_at("balance", "frozen", "available")
      item = read(detail)
      assert_equal %w[account amount channel created_at fee id net number paid_at reason status version withdrawn_at], item.keys.sort
      assert_equal [ "•••• 1234", 200, 19800, 0 ], item.values_at("account", "fee", "net", "status")
      assert_equal [ item ], read("withdrawals").fetch("items")
      assert_empty read("withdrawals?before_id=#{item['id']}")["items"]
      entries = read("income/entries")["items"]
      assert_equal [ 2, 1 ], entries.pluck("kind")
      assert_equal [ -20000, 24000 ], entries.pluck("amount")
      assert_equal [ item["number"], nil ], entries.pluck("withdrawal_number")
      assert_equal [ nil, @row.order_no ], entries.pluck("order_number")
      assert_equal entries.last(1), read("income/entries?before_id=#{entries.first['id']}")["items"]
      get "/api/apps/wechat/#{@apps.first.appid}/#{detail}", headers: auth
      assert_response :ok
      assert_equal item, response.parsed_body
      get @site + detail, headers: other
      assert_response :not_found
      get @site + "income/entries", headers: other
      assert_equal [], response.parsed_body["items"]
      get @site + "withdrawals", headers: other
      assert_equal [], response.parsed_body["items"]
      get @site + "income"
      assert_response :unauthorized
    end
    write("#{detail}/cancel", { version: 0 }, :not_found, other)
    assert_equal [ 4000, 20000 ], balances
  end

  test "verified preview binds account and amount, repeat submit and cancel freeze and release once" do
    settle
    verify_owner
    assert_equal true, read("income")["can_apply"]
    assert_equal [ 1000, 200, 5, 0, { "bank" => %w[account name] } ],
      read("withdrawals/rules").values_at("min_cents", "fee_cents", "daily_limit", "applied", "channels")
    write("withdrawals/preview", draft.merge(account: { account: "invalid", name: "different" }), :not_found)
    quote = write("withdrawals/preview", draft)
    assert_equal %w[account amount available channel fee net ticket], quote.keys.sort
    assert_equal [ 20000, 19800, "•••• 1234" ], quote.values_at("amount", "net", "account")
    submit = { ticket: quote.fetch("ticket"), account: bank_account }
    write("withdrawals", submit.merge(account: bank_account.merge("name" => "新姓名")), :conflict)
    write("withdrawals", submit.merge(ticket: "tampered"), :not_found)
    assert_equal 0, Withdrawal.count
    item = write("withdrawals", submit)
    assert_equal item, write("withdrawals", submit)
    assert_equal 1, Withdrawal.count
    assert_equal [ 4000, 20000 ], balances
    @withdrawal = Withdrawal.sole
    assert_equal item, read(detail)
    version = item.fetch("version")
    write("#{detail}/cancel", { version: version + 1 }, :conflict)
    assert_equal [ 4000, 20000 ], balances
    result = write("#{detail}/cancel", { version: version })
    assert_equal [ 6, nil, 0 ], result.values_at("status", "net", "fee")
    assert result.fetch("withdrawn_at").present?
    assert_equal result, write("#{detail}/cancel", { version: version })
    assert_equal [ 24000, 0 ], balances
    assert_equal [ 3, 2, 1 ], read("income/entries")["items"].pluck("kind")
    assert_equal 1, read("withdrawals/rules")["applied"]
    enable_withdrawals(fee: 200, limit: 1)
    assert_equal false, read("income")["can_apply"]
  end

  test "server rechecks changed limits and rejects duplicate or extra inputs before moving money" do
    settle
    verify_owner
    quote = write("withdrawals/preview", draft)
    enable_withdrawals(fee: 300)
    write("withdrawals", { ticket: quote["ticket"], account: bank_account }, :conflict)
    write("withdrawals/preview", draft.merge(user_id: @worker.id), :bad_request)
    write("withdrawals/preview", draft.merge(amount: 20000.0), :bad_request)
    write("withdrawals/preview", draft.merge(account: bank_account.merge("verified" => "yes")), :bad_request)
    write("withdrawals/preview?amount=1", draft, :bad_request)
    post @site + "withdrawals/preview", params: draft.to_json.sub("{", '{"amount":1,'),
      headers: @auth.merge("Content-Type" => "application/json")
    assert_response :bad_request
    %w[income?user_id=1 income/entries?before_id=0 withdrawals?before_id=2&before_id=1 withdrawals/rules?name=1].each do |path|
      get @site + path, headers: @auth
      assert_response :bad_request
    end
    assert_equal [ 24000, 0 ], balances
    assert_equal 0, Withdrawal.count
  end

  test "a running or paid transfer cannot be cancelled, and its evidence stays private" do
    reserve
    transfer("approve")
    assert_equal 1, read(detail)["status"]
    write("#{detail}/cancel", { version: @withdrawal.reload.lock_version }, :conflict)
    transfer("start")
    assert_equal 5, read(detail)["status"]
    transfer("paid")
    result = read(detail)
    assert_equal 2, result["status"]
    assert result.fetch("paid_at").present?
    assert_equal [ 4, 0, -20000 ], read("income/entries")["items"].first.values_at("kind", "amount", "frozen_change")
    assert_equal [ 4000, 0 ], balances
  end

  test "rejections and failed transfers refund all frozen funds, never show a net payment" do
    reserve
    transfer("reject")
    assert_equal [ 3, 0, nil, "申请人要求更正收款方式" ], read(detail).values_at("status", "fee", "net", "reason")
    @withdrawal = Withdrawal.find_by!(withdrawal_no: apply_withdrawal(20000)[:number])
    %w[approve start failed].each { |decision| transfer(decision) }
    assert_equal [ 4, 0, nil, "银行明确退回本笔转账" ], read(detail).values_at("status", "fee", "net", "reason")
    assert_equal [ 24000, 0 ], balances
    assert_equal [ 4, 3 ], read("withdrawals")["items"].pluck("status")
  end

  private

  def authorized(user, app)
    binding = UserApp.for_app(app).find_by(user: user) || UserApp.create!(user: user, app: app, openid: SecureRandom.hex)
    { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding)[:token]}" }
  end

  def verify_owner
    Rails.application.config.x.withdrawal_owner_verifier = WithdrawalAccount::OwnerCheck.new(@worker, bank_account)
  end

  def settle
    assert_equal :paid, Appointments::CommissionSettlement.call(@row.id)
  end

  def reserve
    settle
    @withdrawal = Withdrawal.find_by!(withdrawal_no: apply_withdrawal(20000)[:number])
  end

  def detail = "withdrawals/#{@withdrawal.withdrawal_no}"
  def balances = @worker.reload.values_at(:balance, :frozen_balance)
  def draft = { amount: 20000, key: "reserve-01", channel: "bank", account: bank_account }

  def read(path)
    get @site + path, headers: @auth
    checked(:ok)
  end

  def write(path, body, status = :ok, headers = @auth)
    post @site + path, params: body, headers: headers, as: :json
    checked(status)
  end

  def checked(status)
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    [ *bank_account.values, "transfer-01", "encrypted_ref", "reserve-01" ].each { |raw| assert_not_includes response.body, raw }
    response.parsed_body if response.body.present?
  end

  def transfer(decision)
    service = Withdrawals::Handling.new(@operator, @withdrawal.id)
    ticket = Withdrawals::Handling.ticket(@withdrawal.reload, @operator)
    args = { decision: decision, ticket: ticket, checked: "1" }
    args[:stamp] = service.verify!(ticket)[:stamp] if decision.in?(%w[approve paid])
    case decision
    when "paid"
      args.merge!(amount: "198", transfer_no: "transfer-01", recipient: bank_account["account"],
        recipient_name: bank_account["name"], proof: fixture_file_upload("cover.jpg", "image/jpeg"))
    when "reject"
      args.merge!(reason: "申请人要求更正收款方式")
    when "failed"
      args.merge!(confirmed_failure: "1", reason: "银行明确退回本笔转账")
    end
    service.call(args)
  end
end
