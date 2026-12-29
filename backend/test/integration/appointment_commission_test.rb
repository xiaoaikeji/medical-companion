require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class AppointmentCommissionTest < ActionDispatch::IntegrationTest
  include AppointmentService
  Flow = Appointments::Completion
  Worker = AppointmentCommissionWorker

  setup do
    @policy = Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
  end

  test "a cash appointment and two supplements post individually at the original deadline only" do
    serving(cash: true)
    first, second = 2.times.map { settle(reserve, setup: false) }
    travel_to first.scheduled_at
    enter(first)
    travel 1.hour
    finish(first)
    enter(second)
    travel 1.hour
    complete
    @policy.update!(settings: { rate_bps: 7000, overtime_bps: 3000, settle_days: 1 })
    travel 3.days - 1.second
    assert_equal :waiting, run_job
    travel 1.second
    first.reload.update!(details: first.details.merge("complaints" => { "a" => { "submitted_at" => Time.current.iso8601 } }))
    assert_equal :paused, run_job(first)
    2.times { assert_equal :paid, run_job }
    2.times { assert_equal :paid, run_job(second) }
    assert_equal [ 23840, 5000 ], Fund.where(user: @worker).order(:id).pluck(:amount)
    assert_equal [ 28840, 0 ], @worker.reload.values_at(:balance, :frozen_balance)
    assert_equal 0, @buyer.reload.balance
    assert_equal 2, Log.where(action: "appointment.commission_paid", target_type: "Order", target_id: @row.id).count
    sign_in create_authorized_admin!(username: "ledger")
    get admins_commissions_path(q: @row.order_no)
    assert_select "tbody tr", count: 3
    assert_select "thead th:nth-child(3)", text: "佣金来源"
    assert_select "tbody tr td:nth-child(2)", text: @row.order_no
    assert_select "tbody tr td:nth-child(3)", text: "加时服务", count: 2
    assert_select "tbody tr td:nth-child(3)", text: "预约服务", count: 1
    assert_select "#commission-#{@row.id}", text: /原计算金额/, count: 0
    assert_select "#commission-#{first.id} a[href=?]", admins_order_path(@row, anchor: "commission-#{first.id}")
    get admins_orders_path(extra: "restore")
    assert_includes response.body, @row.order_no
    get admins_order_path(@row, extra: "restore")
    assert_select "[data-bs-target='#commission-review-#{first.id}']"
    assert_select "#extra-#{first.id} > #commission-#{first.id}.card > .card-header .btn:not(.btn-sm)[data-bs-target]"
    assert_select "[data-bs-target='#commission-review-#{second.id}']", count: 0
    assert_raises(ActiveRecord::RecordNotFound) do
      Appointments::CommissionReview.call(@desk, @row.id, row_id: -1, version: version, row_version: 1,
        decision: "void", amount: nil, reason: "核实原单", checked: "1")
    end
    assert_raises(ActiveRecord::ReadOnlyRecord) { Fund.first.update!(amount: 7) }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { @worker.update!(balance: 10) }
    @row.reload.details["commission"]["cents"] = 77
    refute @row.save
  end

  test "voucher preserves fixed commission after rebind and staff departure" do
    @service.update!(rules: @service.rules.merge("commission" => { "mode" => "fixed", "fixed_cents" => 6000 }))
    finish_service
    assert_equal 0, @row.paid
    @taker.update_columns(user_id: @other.id, status: 3)
    assert @worker.reload.business_history?
    travel 3.days
    assert_equal :paid, run_job
    assert_equal 6000, @worker.reload.balance
    assert_equal 0, @other.reload.balance
    assert_equal @worker.id, Fund.find_by!(order: @row).user_id
  end

  test "rounds one half cent upwards, zero day rule and log failure roll back all balances" do
    @service.update!(price: 1001)
    @policy.update!(settings: { rate_bps: 5000, settle_days: 0 })
    finish_service
    original = Log.method(:record!)
    begin
      Log.define_singleton_method(:record!) { |**| raise "audit failed" }
      assert_raises(RuntimeError) { run_job }
    ensure
      Log.define_singleton_method(:record!, original)
    end
    assert_equal 0, @worker.reload.balance
    assert_empty Fund.where(order: @row)
    assert_equal "pending", @row.reload.details.dig("commission", "status")
    assert_equal :paid, run_job
    assert_equal 501, @worker.reload.balance
  end

  test "a review cannot convert corrupted evidence into an entitlement, even by pausing first" do
    finish_service
    @row.update_columns(details: @row.details.deep_merge("commission" => { "cents" => 50000 }))
    decide("pause")
    assert_raises(Catalog::Error) { decide("retain") }
    travel 4.days
    assert_equal :paused, run_job
    assert_equal 0, @worker.reload.balance
  end

  test "automatic confirmation and a newly opened dispute keep separate evidence" do
    serving
    travel_to @at + 5.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    travel 24.hours
    Flow.recheck!(@row.id, automatic: true)
    assert_equal "auto_completed", @row.reload.fulfillment["completion_method"]
    change_case("disputes", "submitted_at")
    change_case("disputes", "closed_at")
    decide("retain")
    assert_equal :waiting, run_job
    travel 3.days
    assert_equal :paid, run_job
    change_case("risks", "submitted_at")
    assert_equal :paid, run_job
    assert_equal 23840, @worker.reload.balance
  end

  test "pass uses the service price independently of the purchase" do
    @row = booked(card: pass_card)
    begin_service
    travel_to @at + 5.hours
    complete
    travel 3.days
    assert_equal :paid, run_job
    assert_equal 23840, @worker.reload.balance
  end

  test "submitted feedback is not income and no invented deadline when missing" do
    @policy.update!(settings: { rate_bps: 8000 })
    serving
    travel_to @at + 5.hours
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    assert_equal :ineligible, run_job
    Flow.confirm!(@b, @row.id, version: version)
    travel 5.days
    assert_equal :paused, run_job
    assert_nil @row.reload.details.dig("commission", "settle_at")
    assert_empty Fund.where(order: @row)
  end

  test "withdrawal alone cannot clear a second risk, review does not advance the clock or move money" do
    finish_service
    original_due = @row.details.dig("commission", "settle_at")
    change_case("complaints", "submitted_at")
    change_case("risks", "submitted_at")
    travel 4.days
    change_case("complaints", "withdrawn_at")
    assert_equal :paused, run_job
    assert_raises(Catalog::Error) { decide("retain") }
    change_case("risks", "closed_at")
    decide("pause")
    assert_equal :paused, run_job
    assert_raises(Catalog::Error) { decide("adjust", "238.41") }
    decide("adjust", "129.99")
    assert_equal original_due, @row.reload.details.dig("commission", "settle_at")
    assert_equal 0, @worker.reload.balance
    assert_equal :paid, run_job
    assert_equal 12999, @worker.reload.balance
    assert_raises(Catalog::Error) { decide("void") }
    refute_includes Log.where(target_type: "Order", target_id: @row.id).pluck(:details).to_json, "双方核实"
    refute_includes @row.reload.details.to_json, "双方核实"
  end

  test "unresolved handover, inconsistent amount, old version, revoked scope and void" do
    finish_service
    travel 3.days
    original = @row.details.deep_dup
    @row.details["assignment"]["handover"] = { "status" => "manual" }
    @row.save!
    assert_equal :paused, run_job
    assert_raises(Catalog::Error) { decide("retain") }
    @row.reload.update_columns(details: original.deep_merge("commission" => { "cents" => 99999 }))
    assert_equal :paused, run_job
    @row.reload.update_columns(details: original)
    assert_raises(Catalog::Error) { decide("void", nil, version: -1) }
    decide("void")
    assert_equal :void, run_job
    @desk.update!(enabled: false)
    assert_raises(Patients::Denied) { decide("retain") }
    assert_empty Fund.where(order: @row)
  end

  test "finance intersects order, source and payee grants and links back to the same order and account" do
    finish_service
    travel 3.days
    run_job
    sign_in @desk
    get admins_commissions_path
    assert_response :forbidden
    get admins_order_path(@row)
    assert_response :success
    assert_includes response.body, "实际到账"
    assert_not_includes response.body, "资金记录 ID"
    assert_select "[data-bs-target='#commission-review-#{@row.id}']", count: 0
    sign_out @desk
    admin = create_authorized_admin!(username: "finance", role: "operator")
    sign_in admin
    filters = { q: @worker.user_no, app_id: @row.app_id, date_range: @row.completed_at.to_date.iso8601, status: "paid" }
    get admins_commissions_path(filters)
    assert_response :success
    assert_select "tbody tr", count: 1
    assert_includes response.body, "238.4 元"
    assert_includes response.body, "资金记录 ID"
    assert_select "a[href=?]", admins_order_path(@row, anchor: "commission-#{@row.id}")
    get admins_commissions_path(filters.merge(app_id: @apps.last.id))
    assert_select "tbody tr", count: 0
    get admins_commissions_path(date_range: "bad")
    assert_response :unprocessable_content
    get admins_user_path(@worker, page: 2)
    assert_select "a[href*='payee_id=#{@worker.id}']"
    get admins_commissions_path(payee_id: @worker.id, back: { page: 2 }, q: "000XYZ")
    assert_response :success
    assert_select "a[href=?]", admins_user_path(@worker, page: 2)
    assert_includes response.body, "可用余额"
    get admins_taker_path(@taker)
    assert_select "a[href*='taker_id=#{@taker.id}']", text: /佣金明细/
    get admins_commissions_path(taker_id: @taker.id, back: { page: 2 })
    assert_select "a[href=?]", admins_taker_path(@taker, page: 2)
    grant = Setting.find_by!(key: "admin_user_access:#{admin.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @buyer.id ]))
    get admins_commissions_path
    assert_response :success
    assert_not_includes response.body, @row.order_no
    get admins_commissions_path(payee_id: @worker.id)
    assert_response :not_found
    grant.update!(settings: grant.settings.merge("app_ids" => []))
    get admins_commissions_path
    assert_response :forbidden
  end

  test "desk reviews the original only, keeps invalid values, audits and rechecks permissions on post" do
    finish_service
    sign_in @desk
    path = commission_review_admins_order_path(@row, completion: "commission", page: 2)
    form = { row_id: @row.id, version: version, row_version: version, checked: "1", decision: "adjust", amount: "299", reason: "核实原服务" }
    post path, params: { commission_review: form.merge(payee_id: @buyer.id) }
    assert_response :bad_request
    post path, params: { commission_review: form }
    assert_response :unprocessable_content
    assert_select "[data-reopen] input[value='299']"
    assert_select "textarea", text: "核实原服务"
    post path, params: { commission_review: form.merge(amount: "112.05") }
    assert_redirected_to admins_order_path(@row, completion: "commission", page: 2, anchor: "completion")
    follow_redirect!
    assert_includes response.body, "112.05 元"
    assert_includes response.body, "核实原服务"
    assert_select "#commission-review-#{@row.id}", text: /原计算金额.*238.4 元.*人工复核.*112.05 元/m
    audit = Log.find_by!(action: "appointment.commission_review", target_id: @row.id)
    get admins_operation_log_path(audit)
    assert_response :success
    assert_includes response.body, "112.05 元"
    assert_not_includes response.body, "核实原服务"
    post path, params: { commission_review: form.merge(decision: "void", amount: "") }
    assert_response :unprocessable_content
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.last.id ]))
    post path, params: { commission_review: form.merge(version: version, row_version: version) }
    assert_response :not_found
    get admins_operation_log_path(audit)
    assert_response :not_found
    assert_equal 11205, @row.reload.details.dig("commission", "cents")
    assert_equal 0, @worker.reload.balance
  end

  test "a missing receipt, wrong payee, corrupted due time or balance prevents credit" do
    finish_service
    travel 3.days
    original = @row.details.deep_dup
    [ { "commission_payee_id" => @buyer.id }, { "commission_payee_id" => nil },
      { "commission" => { "settle_at" => "yesterday" } }, { "fulfillment_events" => [] },
      { "fulfillment" => { "feedback_required" => nil } }, { "fulfillment" => { "completion_events" => [] } } ].each do |corruption|
      @row.reload.update_columns(details: original.deep_merge(corruption))
      assert_equal :paused, run_job
    end
    receipt = @row.reload.payment
    @row.update_columns(details: original, payment: receipt.except("covered_at"))
    assert_equal :paused, run_job
    @row.reload.update_columns(details: original, payment: receipt)
    User.where(id: @worker.id).update_all(balance: 1)
    assert_raises(Catalog::Error) { run_job }
    assert_empty Fund.where(order: @row)
  end

  private

  def run_job(row = @row) = Worker.new.perform(row.id)

  def complete
    as_worker { Flow.submit!(@session, @row.id, **current(@row.reload)) }
    assert_equal :completed, Flow.confirm!(@b, @row.id, version: version)
    @row.reload
  end

  def finish_service
    serving
    travel_to @at + 5.hours
    complete
  end

  def change_case(kind, field)
    @row.reload
    (@row.details[kind] ||= { "one" => {} })["one"][field] = Time.current.iso8601(6)
    @row.save!
    Flow.recheck!(@row.id)
  end

  def decide(decision, amount = nil, version: @row.reload.lock_version)
    Appointments::CommissionReview.call(@desk, @row.id, row_id: @row.id, version: version, row_version: @row.lock_version,
      decision: decision, amount: amount, reason: "双方核实履约及责任", checked: "1")
  end
end
