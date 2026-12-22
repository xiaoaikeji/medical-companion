require "test_helper"

class PointNavigationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @actor = create_authorized_admin!(username: "reviewer")
    @user = User.create!(platform: "wechat")
    @ledger = Points::Ledger.new(@user)
    sign_in @actor
    @back = { page: "3", q: "林", status: "active" }
  end

  test "source, kind, business number and user list are independent even after invalid preview or conflict" do
    app = App.create!(provider: "wechat", appid: "demo", nickname: "晴天")
    UserApp.create!(user: @user, app: app, openid: "open")
    21.times do |i|
      @ledger.grant!(key: "grant#{i}", number: "D#{i}", amount: 5, source: "delivery", app: app, remark: "完成")
    end
    filters = { back: @back, kind: "grant", origin: app.appid, page: "2" }
    list = admins_user_points_path(@user, filters)
    get list
    assert_select "tbody tr", count: 1
    assert_select "summary", text: /本笔 5 #{Points.unit}全部可用/
    assert_select ".point-origin.d-inline-block.mw-100[data-bs-placement=top][title*='demo']", text: "晴天"
    assert_select "a[href=?]", admins_user_points_path(@user, back: @back), text: "重置筛选"
    assert_select "a[href=?]", admins_user_path(@user, @back)
    start = new_admins_user_point_path(@user, filters)
    assert_select "a[href=?]", start
    get start
    assert_select "input[name*=correction]", count: 0
    token = field(:form_token)
    preview = preview_admins_user_points_path(@user, filters)
    post preview, params: { form_token: token, adjustment: { amount: "0" } }
    assert_response :unprocessable_content
    assert_select "a[href=?]", list, count: 2
    post preview, params: { form_token: token, adjustment: { direction: "manual_add", amount: "5", remark: "补记" } }
    assert_select "form[action=?]", list
    assert_select "a[href=?]", list, count: 2
    confirm = field(:confirm_token)
    add
    post list, params: { confirm_token: confirm }
    assert_response :conflict
    assert_select "a[href=?]", start, text: "刷新并重新核对"
    get admins_user_points_path(@user, number: "D2", back: @back)
    assert_select "a[href=?]", new_admins_user_point_path(@user, number: "D2", back: @back)
    get new_admins_user_point_path(@user, kind: "fake", origin: "private", back: { url: "https://invalid.test", app_id: "9bad", page: "-1" })
    assert_select "a[href=?]", admins_user_points_path(@user), text: "返回明细"
  end

  test "signed reversal rejects overrides, links once, locates new entry and never reverses a reversal" do
    original = add
    context = { number: original.id, back: @back }
    list = admins_user_points_path(@user, context)
    get list
    start = correct_admins_user_point_path(@user, original, context)
    assert_select "a[href=?]", start
    get start
    assert_select "#adjustment_amount", count: 0
    edit = field(:form_token)
    preview = preview_admins_user_points_path(@user, context)
    post preview, params: { form_token: edit, adjustment: { amount: 30, remark: "更正" } }
    assert_response :conflict
    post preview, params: { form_token: edit, adjustment: { remark: "更正" } }
    confirm = field(:confirm_token)
    2.times do
      post list, params: { confirm_token: confirm }
      assert_redirected_to list
    end
    follow_redirect!
    reversal = PointOperation.where(reference_id: original.id).sole
    assert_select "a", text: "查看新流水 ##{reversal.id}"
    assert_equal [ "manual_sub", 20, 0 ], [ reversal.kind, reversal.amount, @user.reload.points ]
    [ original, reversal ].each do |row|
      get correct_admins_user_point_path(@user, row)
      assert_response :conflict
    end
  end

  private

  def add
    @ledger.adjust!(actor: @actor, key: SecureRandom.uuid, direction: "manual_add", amount: 20,
      remark: "补记", revision: Points::Book.read(@user).revision(Points::Settings.current))
  end

  def field(name) = css_select("input[name=#{name}]").sole["value"]
end
