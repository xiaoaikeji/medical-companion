require "test_helper"
require_relative "../support/mini_program_account_lifecycle"

class AdminCancelledAccountStatusesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include MiniProgramAccountLifecycle

  test "existing account, point and coupon pages can display terminal records without offering reactivation" do
    item = coupon
    grant(43)
    confirm_exit(decision(intent))
    operator = create_authorized_admin!(username: "exit_operator", role: "operator")
    sign_in operator
    get admins_users_path(status: "cancelled")
    assert_response :ok
    assert_select "tbody tr", text: /已注销/
    get admins_user_path(@account)
    assert_response :ok
    assert_select ".badge", text: "已注销"
    assert_select "a,button", text: /恢复账号|启用账号/, count: 0
    get admins_user_points_path(@account)
    assert_response :ok
    assert_select "tbody tr", text: /注销放弃 43 分/
    assert_select "tbody tr", text: /本人注销时放弃 43 分/
    assert_select "a", text: /调整积分|纠正/, count: 0
    get admins_point_accounts_path
    assert_response :ok
    assert_select "a[href^=?]", new_admins_user_point_path(@account), count: 0
    get new_admins_user_point_path(@account)
    assert_response :forbidden
    get admins_benefits_path("coupon", state: "closed")
    assert_response :ok
    assert_select "tbody .badge", text: "已关闭"
    get admins_benefit_path("coupon", item)
    assert_response :ok
    assert_select ".badge", text: "已关闭"
    assert_select "form[action=?]", adjust_admins_benefit_path("coupon", item), count: 0
    assert_equal "cancelled", @account.reload.status
  end
end
