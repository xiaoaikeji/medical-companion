require "test_helper"

class FinancialRecordsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "cashier permissions, unconfigured empty state and project scoped records" do
    settings = Rails.application.config.x.payments
    previous = settings.receiver
    sign_in Admin.create!(username: "helpdesk", role: "customer_service")
    [ admins_payment_records_path, admins_refund_records_path ].each do |path|
      get path
      assert_response :forbidden
    end

    operator = Admin.create!(username: "finance", role: "operator")
    sign_in operator
    get admins_payment_records_path
    assert_response :success
    assert_select ".empty-title", text: "暂无收款记录"

    provider = Object.new
    provider.define_singleton_method(:financial_records) do |kind:, admin:|
      raise "wrong scope" unless admin == operator && %w[payments refunds].include?(kind)

      Admin.where(id: admin.id).select(<<~SQL)
        id, created_at AS recorded_at, 'ORDER-001' AS order_no, 'PAY-123' AS payment_no, 'WX-123' AS transaction_no,
        'REF-12' AS refund_no, '部分退款' AS refund_kind, 'processing' AS status, 1234 AS amount_cents, 980 AS cash_cents
      SQL
    end
    settings.receiver = provider
    get admins_payment_records_path(q: "WX-123", date_range: Date.current.iso8601)
    assert_response :success
    assert_select "tbody tr", count: 1
    assert_record_amounts
    assert_select "th", text: "加时时长"
    assert_select "tbody td:nth-child(2)", text: "ORDER-001"
    assert_select "tbody .receipt-duration", text: "—"
    assert_select ".modal .code-block button.code-block-copy[data-bs-toggle='clipboard']", count: 3 do
      assert_select ".clipboard-feedback[hidden]", count: 3
    end
    assert_select ".modal a", count: 0
    get admins_refund_records_path(q: "REF-12", status: "processing")
    assert_response :success
    assert_select "tbody tr", count: 1
    assert_equal %w[ID 业务单号 退款单号 类型 申请金额 实退现金 状态 发起时间 操作], css_select("thead th").map(&:text)
    assert_select ".receipt-table, .receipt-duration, .receipt-issue", count: 0
    assert_select "tbody td:nth-child(2)", text: /ORDER-001.*退款中/m
    assert_select ".modal-body", text: /部分退款/
    assert_select ".modal a", count: 0
    assert_select ".modal [data-bs-toggle='clipboard']", count: 4
    assert_select ".modal #refund-REF-12-refund_no", text: "REF-12"
    assert_select ".modal .border-top .admin-detail-field.g-col-12", count: 5
    assert_select ".modal .g-col-md-6", count: 0
    assert_record_amounts
    get admins_refund_records_path(status: "failed")
    assert_select "tbody tr", count: 0
    get admins_payment_records_path(q: "%")
    assert_select "tbody tr", count: 0
  ensure
    settings.receiver = previous
  end

  test "only present numbers can be copied and missing amounts remain distinct from zero cash" do
    settings = Rails.application.config.x.payments
    previous = settings.receiver
    provider = Object.new
    provider.define_singleton_method(:financial_records) do |kind:, admin:|
      Admin.where(id: admin.id).select(<<~SQL)
        id, created_at AS recorded_at, '000123' AS order_no, NULL::text AS payment_no,
        repeat('7', 64) AS transaction_no, NULL::bigint AS amount_cents, 0 AS cash_cents
      SQL
    end
    settings.receiver = provider
    sign_in Admin.create!(username: "cashier", role: "operator")
    get admins_payment_records_path
    assert_response :success
    assert_select ".modal button[data-bs-toggle='clipboard']", count: 2
    assert_select ".modal [aria-label='复制支付单号'], .modal a", count: 0
    assert_equal [ "000123", "7" * 64 ], css_select(".modal .user-select-all").map(&:text)
    assert_equal [ "—", "0 元" ], css_select(".modal .border-top dd").first(2).map(&:text)
  ensure
    settings.receiver = previous
  end

  private

  def assert_record_amounts
    assert_select "table .text-end", count: 0
    assert_equal [ "12.34 元", "9.8 元" ], css_select("tbody td.financial-amount").map(&:text)
    assert_select ".modal-body dd", text: "12.34 元"
    assert_select ".modal-body dd", text: "9.8 元"
  end
end
