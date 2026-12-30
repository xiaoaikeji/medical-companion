require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service withdrawal_account].each { |name| require_relative "../support/#{name}" }

class WithdrawalsTest < ActionDispatch::IntegrationTest
  include AppointmentService
  include WithdrawalAccount

  setup do
    @operator = create_authorized_admin!(username: "withdraw_ops", role: "operator")
    @service.update!(price: 30000)
    @values[:service_version] = @service.lock_version
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 0 })
    serving(cash: true)
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Appointments::Completion.confirm!(@a, @row.id, version: version)
    assert_equal :paid, Appointments::CommissionSettlement.call(@row.id)
    @other_app = appointment_session(@apps.first, @worker)
    @wallet = withdrawal_service
    assert_equal [ 24000, 0 ], balances
  end

  test "full freeze, historical terms, encrypted destination, inactive taker and the same wallet across apps" do
    enable_withdrawals(fee: 200)
    @taker.update_columns(status: 3)
    plan = preview
    assert_equal [ 24000, 20000, 200, 19800 ], plan.values_at("available", "amount", "fee", "net")
    assert_masked(plan)
    answer = submit_plan(plan)
    assert_masked(answer)
    assert_equal [ 4000, 20000 ], balances
    row = Withdrawal.sole
    assert_match Payments::NUMBER, row.withdrawal_no
    assert_equal @apps.last.id, row.app_id
    assert_masked(row.details)
    assert_equal [ nil, 2, -20000, 20000 ], row.funds.sole.values_at(:order_id, :kind, :amount, :frozen_change)
    enable_withdrawals(fee: 0)
    @worker.update!(nickname: "更名")
    assert_equal 200, withdrawal_service(@other_app).find(answer[:number])[:fee]
    assert_no_difference("Fund.count") { assert_equal answer, submit_plan(plan) }
    assert_raises(Patients::Denied) { withdrawal_service(@a).cancel!(answer[:number]) }
    assert_raises(Patients::Denied) { withdrawal_service(@a).find(answer[:number]) }
    assert_raises(Patients::Denied) { withdrawal_service(@a).request!(ticket: plan["ticket"], account: bank_account) }
    returned = withdrawal_service(@other_app).cancel!(answer[:number])
    assert_equal [ 24000, 0 ], balances
    assert_equal [ "已撤回", 0, nil ], returned.values_at(:status, :fee, :net)
    assert_equal [ 3, 20000, -20000 ], Fund.last.values_at(:kind, :amount, :frozen_change)
    assert_no_difference("Fund.count") do
      assert_equal returned, @wallet.cancel!(answer[:number])
      assert_equal returned, submit_plan(plan)
    end
    assert_equal 2, Log.where(category: "withdrawal").count
    assert_masked(Log.where(category: "withdrawal").pluck(:details))
    assert_raises(Catalog::Error) { apply_withdrawal(1000, session: @other_app) }
    travel_to Time.current.in_time_zone("Asia/Shanghai").tomorrow.beginning_of_day
    assert_equal "待审核", apply_withdrawal(1000, session: @other_app)[:status]
  end

  test "closed channels, invalid proof, current session, amount, stale inputs and fee boundaries" do
    assert_raises(Catalog::Error) { preview }
    enable_withdrawals
    assert_masked preview(service: Withdrawals::Wallet.new(@session))
    assert_raises(Patients::Denied) { preview(service: Withdrawals::Wallet.new(@session, verification: OwnerCheck.new(@other, bank_account))) }
    assert_raises(Catalog::Error) { preview(account: bank_account.except("name")) }
    [ 0, 999, 1000.5, "1000", 24001 ].each { |n| assert_raises(Catalog::Error) { preview(amount: n) } }
    plan = preview
    assert_raises(Catalog::Error) { submit_plan(plan, account: bank_account.merge("account" => "555555551234")) }
    assert_raises(Patients::Denied) { submit_plan(plan.merge("ticket" => "edited")) }
    assert_raises(Patients::Denied) { withdrawal_service(@other_app).request!(ticket: plan["ticket"], account: bank_account) }
    enable_withdrawals(fee: 1000)
    assert_raises(Catalog::Error) { submit_plan(plan) }
    assert_raises(Catalog::Error) { preview(amount: 1000) }
    assert_equal 1, preview(amount: 1001)["net"]
    enable_withdrawals(fee: -1)
    assert_raises(Catalog::Error) { preview }
    enable_withdrawals(fee: 0)
    plan = preview
    @worker.update!(status: "disabled")
    assert_raises(Patients::Denied) { submit_plan(plan) }
    assert_empty Withdrawal.all
    assert_equal [ 24000, 0 ], balances
  end

  test "ownership is rechecked on submit and rebinding cannot move the old funds or change the receipt" do
    enable_withdrawals
    plan = preview
    denied = Withdrawals::Wallet.new(@session, verification: OwnerCheck.new(@other, bank_account))
    assert_raises(Patients::Denied) { denied.request!(ticket: plan["ticket"], account: bank_account) }
    travel 1.day
    assert_raises(Catalog::Error) { submit_plan(plan) }
    @taker.update_columns(user_id: @other.id)
    assert_raises(Catalog::Error) do
      service = Withdrawals::Wallet.new(@c, verification: OwnerCheck.new(@other, bank_account))
      preview(service: service)
    end
    answer = submit_plan(preview)
    row = Withdrawal.sole
    assert_not row.update(details: row.details.merge("revision" => "changed"))
    assert_equal [ 0, 0 ], @other.reload.values_at(:balance, :frozen_balance)
    assert_raises(Patients::Denied) { withdrawal_service(@c).cancel!(answer[:number]) }
    @worker.update!(status: "disabled")
    assert_raises(Patients::Denied) { @wallet.cancel!(answer[:number]) }
    assert_equal [ 4000, 20000 ], balances
    assert_equal 2, Fund.count
  end

  test "masked detail follows field grant, authenticated snapshot and matching log" do
    enable_withdrawals
    apply_withdrawal(10000)
    row = Withdrawal.sole
    event = Log.find_by!(action: "withdrawal.request")
    owner = create_authorized_admin!(username: "wallet_root")
    scope = Setting.find_by!(key: "admin_user_access:#{owner.id}")
    scope.update!(settings: scope.settings.merge("fields" => [ "identifiers" ]))
    sign_in owner
    url = admins_withdrawals_path(record: row.id, from_log: event.id, back: { operation: event.action })
    get url
    assert_includes response.body, "•••• 1234"
    assert_select "a[href=?]", admins_operation_log_path(event, operation: event.action)
    assert_masked(response.body)
    scope.update!(settings: scope.settings.except("fields"))
    get url
    assert_not_includes response.body, "•••• 1234"
    scope.update!(settings: scope.settings.merge("fields" => [ "identifiers" ]))
    row.update_columns(details: row.details.deep_merge("account" => { "encrypted_ref" => "broken" }))
    get url
    assert_response :redirect
    assert_raises(Catalog::Error) { @wallet.cancel!(row.withdrawal_no) }
    assert_equal [ 14000, 10000 ], balances
    assert Withdrawal.sole.pending?
  end

  test "pagination retains original user, search terms and filters" do
    enable_withdrawals(limit: 22)
    21.times { @wallet.cancel!(apply_withdrawal(1000)[:number]) }
    assert_equal [ 24000, 0 ], balances
    sign_in @operator
    filters = { page: 2, payee_id: @worker.id, q: @worker.user_no, channel: "bank", status: "6",
      app_id: @apps.last.id, back: { page: "3", q: "sample" } }
    get admins_withdrawals_path(filters)
    assert_response :ok
    assert_select "tbody tr", 1
    assert_select "a[href=?]", admins_withdrawals_path(filters.merge(record: Withdrawal.first.id))
    assert_select "a[href=?]", admins_user_path(@worker, filters[:back])
    get admins_withdrawals_path(filters.merge(page: 200))
    assert_redirected_to admins_withdrawals_path(filters)
  end

  test "verified WeChat destination, required fields, duplicate key, channel closure and revoked session" do
    form = Withdrawals::Rules.current
    form.wechat = "1"
    form.wechat_fields = [ "name" ]
    form.limit = "2"
    fail_log("settings") { form.save!(@operator) }
    assert_not Setting.exists?(key: "withdrawal")
    form.save!(@operator)
    account = { "name" => "测试收款人", "account" => "test-destination-4499" }
    service = Withdrawals::Wallet.new(@session, verification: OwnerCheck.new(@worker, account, channel: "wechat"))
    args = { amount: 2000, key: "wx-key", channel: "wechat", account: account }
    manual = Withdrawals::Wallet.new(@session)
    assert_raises(Withdrawals::Wallet::VerificationUnavailable) { manual.preview(**args) }
    assert_raises(Catalog::Error) { service.preview(**args.merge(account: account.except("name"))) }
    ticket = service.preview(**args).fetch("ticket")
    assert_raises(Withdrawals::Wallet::VerificationUnavailable) { manual.request!(ticket: ticket, account: account) }
    answer = service.request!(ticket: ticket, account: account)
    assert_equal [ "wechat", "•••• 4499", 2000 ], answer.values_at(:channel, :account, :net)
    conflict = service.preview(**args.merge(amount: 3000))
    assert_raises(Catalog::Error) { service.request!(ticket: conflict["ticket"], account: account) }
    assert_equal [ 22000, 2000 ], balances
    change = Withdrawals::Rules.current
    change.wechat = "0"
    change.save!(@operator)
    assert_raises(Catalog::Error) { service.preview(**args.merge(key: "closed")) }
    assert_equal answer, service.request!(ticket: ticket, account: account)
    UserApp.for_app(@apps.last).where(user_id: @worker.id).update_all(sessions: {})
    assert_raises(Patients::Denied) { service.cancel!(answer[:number]) }
    assert_raises(Patients::Denied) { service.find(answer[:number]) }
    assert_equal "已撤回", withdrawal_service(@other_app).cancel!(answer[:number])[:status]
    assert_equal [ 24000, 0 ], balances
    account.each_value do |raw|
      assert_not_includes [ Withdrawal.sole.details, Log.where(category: "withdrawal").pluck(:details) ].to_s, raw
    end
  end

  test "failed audit and failed reconciliation roll back application and release" do
    enable_withdrawals
    plan = preview
    fail_log("request") { submit_plan(plan) }
    assert_equal [ 24000, 0 ], balances
    assert_empty Withdrawal.all
    answer = submit_plan(plan)
    fail_log("cancel") { @wallet.cancel!(answer[:number]) }
    assert_equal [ 4000, 20000 ], balances
    assert Withdrawal.sole.pending?
    User.where(id: @worker.id).update_all(frozen_balance: 1)
    assert_raises(Catalog::Error) { @wallet.cancel!(answer[:number]) }
    assert_equal 2, Fund.count
    assert Withdrawal.sole.pending?
  end

  test "cash reference is optional, versioned, audited and excluded from withdrawal terms" do
    sign_in @operator
    get admins_withdrawal_settings_path
    assert_response :success
    assert_select "#withdrawal_compensation[placeholder='未设置']"
    assert_select "form.settings-sheet.gap-3 > section.card > .card-header .card-title", count: 3
    assert_select "form.settings-sheet > section.card:last-of-type .card-body #withdrawal_compensation"
    assert_select "form.settings-sheet > div.card > .card-body [data-admin-submit]", count: 1
    assert_not Setting.exists?(key: "withdrawal")
    args = { minimum: "10", limit: "1", fee: "0", bank: "0", wechat: "0",
      revision: css_select("#withdrawal_revision").sole["value"] }
    %w[-1 0.001 1e2 92233720368547758.08].each do |bad|
      patch admins_withdrawal_settings_path, params: { withdrawal: args.merge(compensation: bad) }
      assert_response :unprocessable_content
      assert_equal bad, css_select("#withdrawal_compensation[aria-invalid=true]").sole["value"]
      assert_select "#compensation-error", text: /最多两位小数/
      assert_not Setting.exists?(key: "withdrawal")
    end
    patch admins_withdrawal_settings_path, params: { withdrawal: args.merge(compensation: "25.08") }
    assert_response :see_other
    setting = Setting.find_by!(key: "withdrawal")
    assert_equal 2508, setting.settings["compensation_cents"]
    assert_not Withdrawals::Rules.read(setting).key?("compensation_cents")
    log = Log.where(action: Withdrawals::Rules::ACTION).sole
    get admins_operation_log_path(log)
    assert_response :success
    assert_includes response.body, "未设置 → 25.08 元"
    patch admins_withdrawal_settings_path, params: { withdrawal: args.merge(compensation: "") }
    assert_response :unprocessable_content
    get admins_withdrawal_settings_path
    assert_equal "25.08", css_select("#withdrawal_compensation").sole["value"]
    args[:revision] = css_select("#withdrawal_revision").sole["value"]
    patch admins_withdrawal_settings_path, params: { withdrawal: args.merge(compensation: "0") }
    assert_response :see_other
    assert_equal 0, setting.reload.settings["compensation_cents"]
    follow_redirect!
    assert_equal "0", css_select("#withdrawal_compensation").sole["value"]
    args[:revision] = css_select("#withdrawal_revision").sole["value"]
    patch admins_withdrawal_settings_path, params: { withdrawal: args.merge(compensation: "") }
    assert_response :see_other
    assert_not setting.reload.settings.key?("compensation_cents")
    assert_equal 3, Log.where(action: Withdrawals::Rules::ACTION).count
  end

  test "settings preserve compensation, reject stale edits, audit independently and remain restricted" do
    setting = Setting.create!(key: "withdrawal", settings: { compensation_cents: 3000, other: "kept" })
    sign_in @operator
    get admins_withdrawal_settings_path
    assert_response :success
    assert_select "#withdrawal_minimum[value='10']"
    args = { minimum: "15.01", limit: "2", fee: "2", bank: "1", wechat: "0", bank_fields: [ "name" ],
      revision: css_select("#withdrawal_revision").sole["value"] }
    patch admins_withdrawal_settings_path, params: { withdrawal: args.merge(fee: "-1") }
    assert_response :unprocessable_content
    patch admins_withdrawal_settings_path, params: { withdrawal: args }
    assert_response :see_other
    assert_equal [ 1501, 2, 200, 3000, "kept" ], setting.reload.settings.values_at("min_cents", "daily_limit", "fee_cents", "compensation_cents", "other")
    assert_raises(Catalog::Error) { preview(amount: 1500) }
    patch admins_withdrawal_settings_path, params: { withdrawal: args.merge(fee: "0") }
    assert_response :unprocessable_content
    log = Log.where(action: Withdrawals::Rules::ACTION).sole
    get admins_operation_log_path(log)
    assert_response :success
    assert_includes response.body, "15.01 元"
    assert_not_includes response.body, "kept"
    sign_in @desk
    get admins_withdrawal_settings_path
    assert_response :forbidden
    patch admins_withdrawal_settings_path, params: { withdrawal: args }
    assert_response :forbidden
    get admins_operation_log_path(log)
    assert_response :not_found
  end

  test "financial sources, owner, personnel, scoped links and log visibility are rechecked" do
    enable_withdrawals(limit: 2)
    first = apply_withdrawal(10000)
    other = apply_withdrawal(5000, session: @other_app)
    @wallet.cancel!(other[:number])
    record = Withdrawal.find_by!(withdrawal_no: first[:number])
    log = Log.find_by!(action: "withdrawal.request", target_id: record.id)
    sign_in @operator
    get admins_withdrawals_path(record: record.id)
    assert_response :ok
    assert_select "#withdrawal-detail", text: /冻结余额/
    assert_masked(response.body)
    get admins_withdrawals_path(q: @worker.user_no, status: "6", date_range: Date.current.iso8601, app_id: @apps.first.id)
    assert_response :ok
    assert_includes response.body, other[:number]
    assert_not_includes response.body, first[:number]
    assert_select "nav[aria-label='提现状态'] a.active", text: "已撤回"
    get admins_withdrawals_path(taker_id: @taker.id)
    assert_includes response.body, first[:number]
    get admins_withdrawals_path(payee_id: @worker.id)
    assert_includes response.body, "可用余额"
    get admins_operation_log_path(log)
    assert_response :success
    assert_select "a[href*='withdrawals'][href*='record=']"
    scope = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    scope.update!(settings: scope.settings.merge("app_ids" => [ @apps.last.id ]))
    get admins_withdrawals_path(payee_id: @worker.id, record: record.id)
    assert_response :ok
    assert_includes response.body, first[:number]
    assert_not_includes response.body, other[:number]
    assert_not_includes response.body, "冻结余额"
    assert_not_includes response.body, "本笔后可用"
    get admins_withdrawal_settings_path
    assert_response :forbidden
    scope.update!(settings: scope.settings.merge("user_ids" => [ @other.id ]))
    get admins_withdrawals_path(record: record.id)
    assert_response :not_found
    get admins_operation_log_path(log)
    assert_response :not_found
    sign_in @desk
    get admins_withdrawals_path(record: record.id)
    assert_response :forbidden
  end

  private

  def balances = @worker.reload.values_at(:balance, :frozen_balance)

  def preview(amount: 20000, account: bank_account, service: @wallet)
    service.preview(key: "request", amount: amount, channel: "bank", account: account)
  end

  def submit_plan(plan, account: bank_account)
    @wallet.request!(ticket: plan["ticket"], account: account)
  end

  def assert_masked(value)
    bank_account.each_value { |raw| assert_not_includes value.to_s, raw }
  end

  def fail_log(action)
    original = Log.method(:record!)
    Log.define_singleton_method(:record!) do |**attrs|
      raise "audit failed" if attrs[:action] == "withdrawal.#{action}"
      original.call(**attrs)
    end
    assert_raises(RuntimeError) { yield }
  ensure
    Log.define_singleton_method(:record!, original)
  end
end
