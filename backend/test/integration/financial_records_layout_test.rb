require "test_helper"
%w[appointment_refund_channel appointment_setup appointment_benefits appointment_cash wechat_http_test
  wechat_pay_protocol].each { |name| require_relative "../support/#{name}" }
class FinancialRecordsLayoutTest < ActionDispatch::IntegrationTest
  include AppointmentRefundChannel
  include AppointmentSetup
  include AppointmentBenefits
  include AppointmentCash
  include WechatHttpTest
  include WechatPayProtocol
  include Devise::Test::IntegrationHelpers
  setup do
    install_wechat_stubs
    prepare_appointments
    @mini_program = @apps.first
    @identity = UserApp.for_app(@mini_program).find_by!(user: @buyer)
    @identity.update!(last_sign_in_at: Time.current)
    @pay = Appointments::Payment.new(@a)
    @intake = Appointments::Intake.new(@a)
    @desk = create_authorized_admin!(username: "layout_help", role: "customer_service")
    @transaction = "420000000000000000001"
    @service.update!(price: 29800)
    @values[:service_version] = @service.lock_version
    @sent = 0
  end
  teardown { remove_wechat_stubs }
  def channel_item = @row.reload.cancellation_request

  test "cancelled payments link to the cancellation and an unconfirmed refund keeps its state" do
    @version = "v3"
    @row = submit
    start(@row)
    notify(@row, data(@row))
    assert_response :success
    @row.reload
    sign_in create_authorized_admin!(username: "layout_cash", role: "operator")
    get admins_payment_records_path(q: @row.payment_no)
    assert_select ".modal-footer a[href=?]", admins_order_path(@row)

    @row = Appointments::Cancellation.request!(@b, @row.id, version: @row.lock_version, reason: "time")
    get admins_payment_records_path(q: @row.payment_no)
    assert_select ".modal-footer a[href=?]", admins_order_path(@row, anchor: "cancellation")

    quote = Appointments::RefundReview.preview(@desk, @row.id, changes: {})
    item = Appointments::RefundReview.approve!(@desk, @row.id, ticket: quote.ticket, changes: {}, note: "已核实本单退款方案")
    @number, @amount = item.values_at("refund_no", "amount_cents")
    @runner = Appointments::RefundExecution.new(@row.id, refund_no: @number, http: HttpConnection)
    lookup(status: 404) { { "code" => "RESOURCE_NOT_EXISTS" } }
    assert_raises(Payments::RefundNotFound) { send_once { raise Faraday::TimeoutError } }
    get admins_payment_records_path(q: @row.payment_no)
    assert_select ".modal-footer a[href=?]", admins_order_path(@row, anchor: "cancellation")
    get admins_refund_records_path(q: @number, status: "verify")
    assert_response :success
    assert_select "tbody tr", 1
    assert_refund_cell 1, [ "退款中", "blue" ], "退款待核账"
    assert_type_badge 1, "预约取消", "indigo"
  end

  test "follow-up alerts sit beside the refund state instead of replacing it" do
    settings = Rails.application.config.x.payments
    previous = settings.receiver
    provider = Object.new
    provider.define_singleton_method(:financial_records) do |kind:, admin:|
      columns = "sample.*, 'ORDER' AS order_no, 'PAY' AS payment_no, 'WX' AS transaction_no, " \
        "100 AS amount_cents, NULL::bigint AS cash_cents, 0 AS refunded_total, 100 AS ceiling_cents, " \
        "100 AS reserved_cents, NULL::bigint AS suggested_cents"
      Admin.where(id: admin.id).joins(<<~SQL).select(columns)
        CROSS JOIN (VALUES
          (10, now(), 'R10', 'cancellation', '预约取消', 'requested', NULL, false),
          (9, now(), 'R9', NULL, '预约取消', 'approved', NULL, false),
          (8, now(), 'R8', 'service', '服务售后', 'approved', NULL, false),
          (7, now(), 'R7', 'pass', '购卡退款', 'rejected', NULL, false),
          (6, now(), 'R6', 'fee', '会费退款', 'unknown', NULL, false),
          (5, now(), 'R5', 'cancellation', '预约取消', 'processing', 'unknown', false),
          (4, now(), 'R4', 'cancellation', '预约取消', 'succeeded', NULL, true),
          (3, now(), 'R3', 'overtime', '加时退款', 'succeeded', NULL, true),
          (2, now(), 'R2', 'service', '服务售后', 'failed', 'unknown', true),
          (1, now(), 'R1', 'service', '部分退款', 'succeeded', NULL, false)
        ) AS sample(id, recorded_at, refund_no, request_kind, refund_kind, status, refund_issue, benefits_pending)
      SQL
    end
    settings.receiver = provider
    sign_in create_authorized_admin!(username: "layout_finance", role: "operator")
    get admins_refund_records_path
    assert_response :success
    assert_select "tbody tr", 10
    [ [ "待审核", "orange" ], [ "已通过", "blue" ], [ "核准待出款", "blue" ], [ "已驳回", "secondary" ],
      [ "待核账", "orange" ] ].each.with_index(1) { |state, row| assert_refund_cell row, state }
    assert_refund_cell 6, [ "退款中", "blue" ], "退款待核账"
    assert_refund_cell 7, [ "已退款", "success" ], "权益待处理"
    assert_refund_cell 8, [ "已退款", "success" ], "佣金待复核"
    assert_refund_cell 9, [ "退款失败", "danger" ], "退款待核账", "权益待处理"
    assert_refund_cell 10, [ "已退款", "success" ]
    [ [ "预约取消", "indigo" ], [ "预约取消", "indigo" ], [ "服务售后", "purple" ], [ "购卡退款", "pink" ],
      [ "会费退款", "teal" ], [ "预约取消", "indigo" ], [ "预约取消", "indigo" ], [ "加时退款", "cyan" ],
      [ "服务售后", "purple" ], [ "部分退款", "secondary" ] ].each.with_index(1) do |(label, tone), row|
      assert_type_badge row, label, tone
    end
  ensure
    settings.receiver = previous if provider
  end

  test "each list prints only its own identifiers, in full and without a tooltip" do
    settings = Rails.application.config.x.payments
    previous = settings.receiver
    provider = Object.new
    provider.define_singleton_method(:financial_records) do |kind:, admin:|
      Admin.where(id: admin.id).select(<<~SQL)
        id, created_at AS recorded_at, repeat('1', 12) AS order_no, repeat('2', 20) AS payment_no,
        repeat('3', 28) AS transaction_no, repeat('4', 20) AS refund_no, repeat('5', 23) AS channel_refund_no,
        repeat('6', 20) AS previous_refund_no, repeat('7', 12) AS original_number, '30' AS extra_minutes,
        1 AS segment_number, 'processing' AS status, '预约取消' AS refund_kind, 100 AS amount_cents, 100 AS cash_cents
      SQL
    end
    settings.receiver = provider
    sign_in create_authorized_admin!(username: "layout_numbers", role: "operator")
    get admins_refund_records_path
    assert_response :success
    assert_listed_numbers "业务单号" => "1" * 12, "退款单号" => "4" * 20
    get admins_payment_records_path
    assert_response :success
    # The transaction number also sits under the payment number for cards without room for its column.
    assert_listed_numbers "业务单号" => "1" * 12, "支付单号" => "2" * 20, "微信交易号" => "3" * 28
    assert_select "tbody .record-extra[data-label='微信交易号']", text: "3" * 28, count: 1
  ensure
    settings.receiver = previous if provider
  end

  test "payment rows keep their columns and badge only the existing reconciliation flag" do
    settings = Rails.application.config.x.payments
    previous = settings.receiver
    provider = Object.new
    provider.define_singleton_method(:financial_records) do |kind:, admin:|
      columns = "sample.*, 'ORDER' AS order_no, 'PAY' AS payment_no, 'WX' AS transaction_no, " \
        "100 AS amount_cents, 100 AS cash_cents"
      Admin.where(id: admin.id).joins(<<~SQL).select(columns)
        CROSS JOIN (VALUES (2, now(), 'cash'), (1, now(), NULL)) AS sample(id, recorded_at, payment_issue)
      SQL
    end
    settings.receiver = provider
    sign_in create_authorized_admin!(username: "layout_receipts", role: "operator")
    get admins_payment_records_path
    assert_response :success
    assert_equal %w[ID 业务单号 支付单号 微信交易号 加时时长 应付金额 实付现金 核账提示 付款时间 操作], css_select("thead th").map(&:text)
    assert_select "tbody tr:nth-child(1) .receipt-issue > .badge.bg-orange-lt", text: "待核账"
    assert_select "tbody tr:nth-child(2) .receipt-issue > .text-secondary", text: "—"
    assert_select "tbody .badge", 1
    assert_select "tbody td:nth-child(2)", text: "ORDER", count: 2
  ensure
    settings.receiver = previous if provider
  end

  private

  def assert_listed_numbers(numbers)
    assert_equal numbers, css_select("tbody .record-line").to_h { |node| [ node["data-label"], node.text.strip ] }
    assert_select "tbody .record-line .text-nowrap", count: css_select("tbody .record-line").size
    assert_select "tbody .record-line [data-list-text], tbody .record-line .text-truncate", count: 0
    assert_select "thead th:first-child.px-2:not(.px-lg-1)", text: "ID"
  end

  # The second cell is the compact summary; the fourth and seventh are the desktop type and status columns.
  def assert_refund_cell(row, state, *alerts)
    expected = [ state, *alerts.map { |label| [ label, "orange" ] } ].map { |label, tone| [ label, "badge bg-#{tone}-lt" ] }
    compact = css_select("tbody tr:nth-child(#{row}) > td:nth-child(2) .record-summary > .badge:not(.record-kind)")
    desktop = css_select("tbody tr:nth-child(#{row}) > td:nth-child(7) .badge")
    [ compact, desktop ].each { |nodes| assert_equal expected, nodes.map { |node| [ node.text, node["class"] ] } }
  end

  def assert_type_badge(row, label, tone)
    [ "td:nth-child(2) .record-summary", "td:nth-child(4)" ].each do |cell|
      assert_select "tbody tr:nth-child(#{row}) > #{cell} > .record-kind.badge.bg-#{tone}-lt", text: label, count: 1
    end
  end
end
