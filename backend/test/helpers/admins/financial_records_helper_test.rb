require "test_helper"

class Admins::FinancialRecordsHelperTest < ActionView::TestCase
  test "displays cents as yuan without padding and distinguishes zero from unknown" do
    assert_equal "10 元", financial_amount(1000)
    assert_equal "10.01 元", financial_amount(1001)
    assert_equal "10.5 元", financial_amount(1050)
    assert_equal "0 元", financial_amount(0)
    assert_equal "—", financial_amount(nil)
  end
end
