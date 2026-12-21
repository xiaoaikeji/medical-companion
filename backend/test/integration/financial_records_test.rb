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
    get admins_refund_records_path(q: "REF-12", status: "processing")
    assert_response :success
    assert_select "tbody tr", count: 1
    assert_select ".modal-body", text: /部分退款/
    assert_record_amounts
    get admins_refund_records_path(status: "failed")
    assert_select "tbody tr", count: 0
    get admins_payment_records_path(q: "%")
    assert_select "tbody tr", count: 0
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
