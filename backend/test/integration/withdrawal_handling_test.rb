require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service withdrawal_account].each { |name| require_relative "../support/#{name}" }

class WithdrawalHandlingTest < ActionDispatch::IntegrationTest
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
    @wallet = withdrawal_service
    @peer = create_authorized_admin!(username: "transfer_peer")
    enable_withdrawals(fee: 200, limit: 5)
    @withdrawal = request_row(20000)
  end

  test "pending, exclusive handling and paid, preserving the original terms and one final entry" do
    original = @withdrawal.details.deep_dup
    grant = instruction("approve")
    assert_equal :recorded, submit_transfer(grant)
    assert_equal :replayed, submit_transfer(grant)
    assert_equal [ 1, @operator.id, nil ], @withdrawal.reload.values_at(:status, :reviewer_id, :handler_id)
    assert_equal [ 4000, 20000 ], balances
    assert_raises(Catalog::Error) { @wallet.cancel!(@withdrawal.withdrawal_no) }
    assert_raises(Patients::Denied) { service.verify!(ticket) }
    assert_raises(Patients::Denied) { submit_transfer(instruction("reject", verify: false)) }
    enable_withdrawals(fee: 1000)
    @taker.update_columns(user_id: @other.id)
    claim = instruction("start")
    submit_transfer(claim)
    assert_equal :replayed, submit_transfer(claim)
    assert_equal [ 4000, 20000 ], balances
    assert_equal @operator.id, @withdrawal.reload.handler_id
    assert_raises(Patients::Denied) { service(@peer).verify!(ticket(@peer)) }
    assert_not @withdrawal.update(handler_id: @peer.id)
    payment = instruction("paid")
    assert_equal :recorded, submit_transfer(payment)
    assert_equal :replayed, submit_transfer(payment)
    assert_equal [ 4000, 0 ], balances
    assert_equal original, @withdrawal.reload.details.slice(*original.keys)
    assert_equal [ 2, "transfer-01", 19800 ], [ @withdrawal.status, @withdrawal.transfer_reference, @withdrawal.net ]
    [ *bank_account.values, "transfer-01" ].each { |value| assert_not_includes @withdrawal.attributes.to_s, value }
    assert_equal [ 4, 0, -20000, 4000, 0 ], Fund.last.values_at(:kind, :amount, :frozen_change, :balance, :frozen_balance)
    assert_equal [ 1, 2, 4 ], Fund.order(:id).pluck(:kind)
    assert_equal "已打款", @wallet.find(@withdrawal.withdrawal_no)[:status]
    assert_raises(Catalog::Error) { submit_transfer(payment.merge(transfer_no: "different")) }
    assert_raises(Catalog::Error) { @wallet.cancel!(@withdrawal.withdrawal_no) }
    event = Log.where(action: "withdrawal.paid").sole
    assert_equal @worker.id, Withdrawals::Notice.pending(event.id)[:user_id]
    assert_nil Withdrawals::Notice.pending(Log.find_by!(action: "withdrawal.approve").id)
    assert_equal :pending, WithdrawalNoticeWorker.new.perform(event.id)
    assert_private Log.where(category: "withdrawal").pluck(:details)
    assert_equal 1, @withdrawal.transfer_proofs.count
  end

  test "reject requires a reason, releases the entire hold and wins against stale approval" do
    approval = instruction("approve")
    rejection = instruction("reject")
    assert_raises(Catalog::Error) { submit_transfer(rejection.merge(reason: " ")) }
    assert_raises(Catalog::Error) { submit_transfer(rejection.merge(reason: bank_account["account"])) }
    assert_equal :recorded, submit_transfer(rejection)
    assert_equal :replayed, submit_transfer(rejection)
    assert_raises(Catalog::Error) { submit_transfer(approval) }
    assert_equal [ 24000, 0 ], balances
    assert_equal 3, @withdrawal.reload.status
    assert_equal [ "已驳回", 0, nil, rejection[:reason] ], @wallet.find(@withdrawal.withdrawal_no).values_at(:status, :fee, :net, :reason)
    assert_equal [ 1, 2, 3 ], Fund.order(:id).pluck(:kind)
    assert_not_includes @withdrawal.details.to_s, rejection[:reason]
    assert_equal "withdrawal.reject", Withdrawals::Notice.pending(Log.last.id)[:action]
  end

  test "unknown outcomes keep the hold, only a verified failure may release funds" do
    start_transfer
    failure = instruction("failed")
    [ { reason: "" }, { reason: "超时无回执" }, { confirmed_failure: "0" }, { decision: "unknown" }, { checked: "0" } ].each do |invalid|
      assert_raises(Catalog::Error) { submit_transfer(failure.merge(invalid)) }
    end
    assert_equal [ 4000, 20000 ], balances
    assert_equal 5, @withdrawal.reload.status
    assert_equal :recorded, submit_transfer(failure)
    assert_equal :replayed, submit_transfer(failure)
    assert_equal 4, @withdrawal.reload.status
    assert_equal [ 24000, 0 ], balances
    assert_equal "withdrawal.failed", Withdrawals::Notice.pending(Log.last.id)[:action]
    assert_equal [ 1, 2, 3 ], Fund.order(:id).pluck(:kind)
  end

  test "owner withdrawal, stale ticket, wrong admin, missing verification and invalid holds" do
    decision = instruction("approve")
    assert_raises(Catalog::Error) { submit_transfer(decision.except(:stamp)) }
    assert_raises(Patients::Denied) { submit_transfer(decision.merge(ticket: "changed")) }
    assert_raises(Patients::Denied) { service(@peer).call(decision) }
    assert_raises(Patients::Denied) { service(@desk).call(instruction("reject", actor: @desk)) }
    User.where(id: @worker.id).update_all(frozen_balance: 1)
    assert_raises(Catalog::Error) { submit_transfer(decision) }
    User.where(id: @worker.id).update_all(frozen_balance: 20000)
    @wallet.cancel!(@withdrawal.withdrawal_no)
    assert_raises(Catalog::Error) { submit_transfer(decision) }
    assert_equal [ 24000, 0 ], balances
    assert_equal 6, @withdrawal.reload.status
  end

  test "evidence is mandatory, scoped to one payment, unique and encrypted" do
    start_transfer
    input = instruction("paid")
    [ { amount: "200" }, { amount: "198.001" }, { recipient: "wrong" }, { recipient_name: "错误" },
      { transfer_no: "" }, { transfer_no: "  " }, { stamp: nil } ].each do |invalid|
      assert_raises(Catalog::Error) { submit_transfer(input.merge(invalid)) }
    end
    assert_raises(MediaUpload::Invalid) { submit_transfer(input.except(:proof)) }
    assert_raises(MediaUpload::Invalid) { submit_transfer(input.merge(proof: fixture_file_upload("cover.jpg", "image/png"))) }
    assert_equal [ 4000, 20000 ], balances
    submit_transfer(input)
    paid = @withdrawal.reload
    proof = paid.transfer_proofs_attachments.sole
    assert_equal "application/octet-stream", proof.blob.content_type
    type, bytes = service.proof!(proof.id, "view")
    assert_equal "image/jpeg", type
    assert_not_equal bytes, proof.blob.download
    assert_raises(Patients::Denied) { service(@peer).proof!(proof.id, "download") }
    @withdrawal = request_row(3000)
    start_transfer
    next_input = instruction("paid").merge(amount: "28")
    assert_raises(Catalog::Error) { submit_transfer(next_input) }
    assert_raises(Catalog::Error) { submit_transfer(next_input.merge(transfer_no: "other")) }
    assert_raises(Patients::Denied) { service.proof!(proof.id, "view") }
    assert_equal [ 1000, 3000 ], balances
    assert @withdrawal.reload.processing?
    assert_empty @withdrawal.transfer_proofs
  end

  test "failed audit retains the original transfer, cleans blobs and permits registration only once" do
    start_transfer
    payment = instruction("paid")
    original = Log.method(:record!)
    begin
      Log.define_singleton_method(:record!) do |**attrs|
        raise "audit failed" if attrs[:action] == "withdrawal.paid"
        original.call(**attrs)
      end
      assert_no_difference("ActiveStorage::Blob.count") do
        assert_raises(RuntimeError) { submit_transfer(payment) }
      end
    ensure
      Log.define_singleton_method(:record!, original)
    end
    assert_equal [ 4000, 20000 ], balances
    assert @withdrawal.reload.processing?
    assert_empty @withdrawal.transfer_proofs
    assert_equal :recorded, submit_transfer(payment)
    assert_equal :replayed, submit_transfer(payment)
    assert_equal [ 4000, 0 ], balances
  end

  test "view stays read only, list links open only the authorized current step without changing the withdrawal" do
    sign_in @operator
    context = { payee_id: @worker.id, back: { page: 2 }, q: @worker.user_no, app_id: @withdrawal.app_id }
    detail = context.merge(record: @withdrawal.id)
    [ [ 0, "审核提现" ], [ 1, "标记打款中" ], [ 5, "登记打款结果" ] ].each do |state, label|
      action = admins_withdrawals_path(detail.merge(handle: state))
      assert_no_difference([ "Fund.count", "Log.where(category: 'withdrawal').count", "@withdrawal.reload.lock_version" ]) do
        get admins_withdrawals_path(context)
        assert_select "td a[href=?]", admins_withdrawals_path(detail), text: "查看"
        assert_select "td a[href=?]", action, text: label
        get admins_withdrawals_path(detail)
        assert_select "#withdrawal-detail[data-reopen]"
        assert_select "#withdrawal-handling, #transfer_review_ticket", false
        get action
        assert_select "#withdrawal-handling[data-reopen] .modal-title", text: label
        assert_select "#withdrawal-detail", false
        assert_select "form[action=?]", handle_admins_withdrawal_path(@withdrawal, context.merge(handle: state))
        assert_private response.body
      end
      if state == 5
        sign_in @peer
        get admins_withdrawals_path(context)
        assert_select "td a", count: 1, text: "查看"
        get action
        assert_response :not_found
        sign_in @operator
      end
      submit_transfer(instruction({ 0 => "approve", 1 => "start", 5 => "paid" }.fetch(state)))
      get action
      assert_response :not_found
    end
    get admins_withdrawals_path(context)
    assert_select "td a", count: 1, text: "查看"
  end

  test "only the current scoped handler can submit or view, logs and ordinary responses stay masked" do
    sign_in @operator
    get admins_withdrawals_path(record: @withdrawal.id, handle: 0)
    assert_response :success
    assert_select "#withdrawal-handling[data-reopen]"
    assert_private response.body
    receipt = css_select("#transfer_review_ticket").sole["value"]
    post verify_account_admins_withdrawal_path(@withdrawal), params: { ticket: receipt }
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    info = response.parsed_body
    assert_equal bank_account, info["account"]
    post handle_admins_withdrawal_path(@withdrawal, q: @worker.user_no), params: {
      transfer_review: { ticket: receipt, stamp: info["stamp"], decision: "approve", checked: "1" }
    }
    assert_redirected_to admins_withdrawals_path(q: @worker.user_no)
    post verify_account_admins_withdrawal_path(@withdrawal), params: { ticket: receipt }
    assert_response :not_found
    submit_transfer(instruction("start"))
    sign_in @peer
    get admins_withdrawals_path(record: @withdrawal.id)
    assert_select "#withdrawal-handling", false
    sign_in @operator
    payment = instruction("paid")
    scope = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    restored = scope.settings.deep_dup
    scope.update!(settings: restored.merge("app_ids" => [ @apps.first.id ]))
    post handle_admins_withdrawal_path(@withdrawal), params: { transfer_review: payment }
    assert_response :not_found
    scope.update!(settings: restored)
    post handle_admins_withdrawal_path(@withdrawal), params: { transfer_review: payment }
    assert_response :see_other
    assert @withdrawal.reload.paid?
    get admins_withdrawals_path(record: @withdrawal.id)
    assert_response :success
    assert_select "form[action=?]", transfer_proof_admins_withdrawal_path(@withdrawal), 2
    assert_not_includes response.body, bank_account["account"]
    proof_url = transfer_proof_admins_withdrawal_path(@withdrawal)
    proof_info = { attachment_id: @withdrawal.details["proof_id"], mode: "download" }
    post proof_url, params: proof_info
    assert_response :ok
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "image/jpeg", response.media_type
    event = Log.find_by!(action: "withdrawal.paid")
    get admins_operation_log_path(event)
    assert_response :success
    assert_private response.body
    assert_includes response.body, "198 元"
    scope.update!(settings: restored.merge("user_ids" => [ @buyer.id ]))
    post proof_url, params: proof_info
    assert_response :not_found
    get admins_operation_log_path(event)
    assert_response :not_found
    sign_in @desk
    post proof_url, params: proof_info
    assert_response :not_found
  end

  private

  def request_row(amount)
    Withdrawal.find_by!(withdrawal_no: apply_withdrawal(amount)[:number])
  end

  def service(actor = @operator) = Withdrawals::Handling.new(actor, @withdrawal.id)
  def ticket(actor = @operator) = Withdrawals::Handling.ticket(@withdrawal.reload, actor)
  def balances = @worker.reload.values_at(:balance, :frozen_balance)
  def submit_transfer(data) = service.call(data)

  def instruction(decision, actor: @operator, verify: true)
    current_ticket = ticket(actor)
    args = { decision: decision, ticket: current_ticket, checked: "1" }
    if verify && decision.in?(%w[approve paid])
      args[:stamp] = service(actor).verify!(current_ticket)[:stamp]
    end
    case decision
    when "paid"
      args.merge!(amount: "198", transfer_no: "transfer-01", recipient: bank_account["account"],
        recipient_name: bank_account["name"], proof: fixture_file_upload("cover.jpg", "image/jpeg"))
    when "reject"
      args.merge!(reason: "申请人要求更正收款方式")
    when "failed"
      args.merge!(confirmed_failure: "1", reason: "银行明确退回本笔转账")
    end
    args
  end

  def start_transfer
    submit_transfer(instruction("approve"))
    submit_transfer(instruction("start"))
  end

  def assert_private(data)
    [ *bank_account.values, "transfer-01", "encrypted_ref" ].each { |raw| assert_not_includes data.to_s, raw }
  end
end
