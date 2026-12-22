require "test_helper"
require_relative "../support/shop_points"
require_relative "../support/membership_policies"

class MarketingNavigationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @marketing = [ Marketing.coupons, Marketing.plans ]
    Marketing.coupons = Marketing.plans = nil
    @old = [ Points.policy, Memberships.policy, Admins::UserAccess.policy ]
    @admin = create_authorized_admin!(username: "marketing", role: "super_admin")
    sign_in @admin
    @user = User.create!(platform: "wechat", nickname: "小禾")
    @ledger = Points::Ledger.new(@user)
    Points.policy = ShopPoints
    Memberships.policy = HomeMembership
  end

  teardown do
    Marketing.coupons, Marketing.plans = @marketing
    Points.policy, Memberships.policy, Admins::UserAccess.policy = @old
  end

  test "page totals match replay before and after expiry cleanup, release and settlement" do
    grant(780, 5)
    hold = @ledger.hold!(key: "H", source: "shop", number: "H", amount: 100, deadline: 3.days.from_now)
    grant(30, 1)
    travel 2.days do
      compare(810, 680, 100, 680)
      get admins_point_accounts_path(q: @user.user_no)
      assert_response :ok
      assert_select "tbody tr", count: 1
      assert_select "thead th.list-user-no", text: "用户编号"
      assert_select "tbody td:nth-child(2)", text: @user.display_name
      assert_select "tbody td.list-user-no", text: @user.user_no
      assert_select "tbody td.marketing-summary", text: /680$/
      assert_select "thead button[title*='7 天']"
      assert_select ".marketing-actions .btn svg.icon", count: 2
      get new_admins_user_point_path(@user, back: { from: "accounts", q: "小禾", page: 2 })
      assert_select "a[href=?]", admins_point_accounts_path(q: "小禾", page: 2)
      assert_includes response.body, "780 起算"
      @ledger.expire!
      compare(780, 680, 100, 680)
      @ledger.settle!(key: "S", hold: hold, outcome: :paid, paid_at: Time.current)
      compare(680, 680, 0, 680)
      lock = @ledger.hold!(key: "H2", source: "shop", number: "H2", amount: 50, deadline: 1.hour.from_now)
      @ledger.settle!(key: "R", hold: lock, outcome: :closed)
      compare(680, 680, 0, 680)
    end
  end

  test "flows narrow the query only and locate an exact operation with original filters" do
    app = App.create!(provider: "wechat", appid: "one", nickname: "店铺")
    UserApp.create!(user: @user, app: app, openid: "buyer")
    op = grant(42, 0, app)
    grant(100, 4)
    other = User.create!(platform: "wechat", nickname: "未授权")
    ShopPoints.delivered(other, "private")
    Admins::UserAccess.policy = ->(_) { { user_ids: [ @user.id ], app_ids: [ app.id ], fields: [] } }
    sign_in Admin.create!(username: "limited", role: "operator")
    filters = { q: op.number, app_id: app.id, kind: "grant", date_range: Date.current.iso8601 }
    get admins_point_flows_path(filters)
    assert_response :ok
    assert_select ".point-origin[title*=one]", text: "店铺"
    assert_select "tbody td.list-user-no", text: @user.user_no
    assert_select "tbody tr", count: 1
    assert_select ".marketing-actions a.btn-info svg.icon"
    get css_select("tbody a").last["href"]
    assert_select "details[open]"
    assert_select "a[href=?]", admins_point_flows_path(filters)
    assert_select "dd", text: "142"
    get admins_point_flows_path
    assert_select "tbody tr", count: 2
    refute_includes response.body, "未授权"
    get admins_point_flows_path(date_range: "2026-02-31")
    assert_response :unprocessable_content
    assert_select "tbody tr", count: 0
    get admins_point_accounts_path(q: "13800000000")
    refute_includes response.body, "13800000000"
    get new_admins_user_point_path(@user)
    assert_response :forbidden
  end

  test "settings, two lists, adjustment, correction and levels can be delegated separately" do
    get admins_point_settings_path
    assert_select "nav[aria-label=营销设置] a", count: 2
    assert_select "#sidebar-menu a", text: "营销设置", count: 1
    op = @ledger.adjust!(actor: @admin, key: "orig", direction: "manual_add", amount: 2, remark: "补记",
      revision: Points::Book.read(@user).revision(Points::Settings.current))
    get correct_admins_user_point_path(@user, op)
    token = css_select("input[name=form_token]").sole["value"]
    rights = %i[read accounts adjust]
    Points.policy = ShopPoints.clone
    Points.policy.define_singleton_method(:separate_permissions?) { true }
    Points.policy.define_singleton_method(:permissions) { |*| rights }
    post preview_admins_user_points_path(@user), params: { form_token: token, adjustment: { remark: "撤回" } }
    assert_response :forbidden
    get admins_point_flows_path
    assert_response :forbidden
    get admins_point_accounts_path
    assert_response :ok
    assert_select "#sidebar-menu a[href=?]", admins_membership_settings_path, text: "营销设置"
    Memberships.policy = HomeMembership.clone
    Memberships.policy.define_singleton_method(:separate_permissions?) { true }
    Memberships.policy.define_singleton_method(:permissions) { |*| [ :levels ] }
    get admins_membership_levels_path
    assert_response :ok
    assert_select "a", text: "新增等级", count: 0
    assert_select "#sidebar-menu a", text: "营销设置", count: 0
    post admins_membership_levels_path
    assert_response :forbidden
    Points.policy = Memberships.policy = nil
    get admins_point_flows_path
    assert_response :not_found
    get admins_point_accounts_path
    assert_response :not_found
    get admins_users_path
    assert_select "#sidebar-menu", text: /营销管理/, count: 0
  end

  test "one page query for many accounts including a household service and a split recovery" do
    Points.policy = ShopPoints.clone
    Points.policy.define_singleton_method(:label) { "积分" }
    Points.policy.define_singleton_method(:titles) { { "grant" => "完工奖励" } }
    users = Array.new(20) { User.create!(platform: "wechat") }
    first = grant(30, 2)
    grant(80, 3)
    hold = @ledger.hold!(key: "clean", source: "home", number: "W1", amount: 20, deadline: 1.hour.from_now)
    @ledger.settle!(key: "done", hold: hold, outcome: :paid, paid_at: Time.current)
    @ledger.revoke!(key: "refund", grant: first, number: "RET", amount: 30, remark: "返工")
    compare(60, 60, 0, 60)
    assert_queries_count(1) { Points::AccountPage.read(users.map(&:id)) }
    get admins_point_flows_path
    assert_select "h1", text: "积分流水"
    assert_select "tbody td", text: "完工奖励"
    get admins_point_accounts_path(page: 2)
    assert_select "tbody tr", count: 1
  end

  private

  def grant(amount, days, app = nil)
    key = "reward-#{amount}"
    @ledger.grant!(key: key, number: key, source: "shop", amount: amount, remark: "奖励", days: days, app: app)
  end

  def compare(*expected)
    book = Points::Book.read(@user)
    assert_equal expected.first(3), [ book.balance, book.available, book.held ]
    assert_equal expected, Points::AccountPage.read([ @user.id ]).fetch(@user.id).values_at("balance", "available", "held", "soon")
  end
end
