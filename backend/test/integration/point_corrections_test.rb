require "test_helper"

class PointCorrectionsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @operator = create_authorized_admin!(username: "first_operator", role: "operator")
    @peer = create_authorized_admin!(username: "other_operator", role: "operator")
    @user = User.create!(platform: "wechat", nickname: "积分账户")
    @other = User.create!(platform: "douyin")
    @ledger = Points::Ledger.new(@user)
    @original = adjust(100)
    sign_in @operator
  end

  test "manual form and signed correction stay separate through preview, rollback and retry" do
    get new_admins_user_point_path(@user)
    assert_select "#adjustment_amount"
    assert_select "#content form.card > .card-header > h2.card-title", count: 1, text: "调整内容"
    refute_includes response.body, "纠正"
    refute_includes response.body, "原操作编号"
    post preview_admins_user_points_path(@user), params: { form_token: field(:form_token),
      adjustment: { correction_id: @original.id, direction: "manual_sub", amount: 100, remark: "伪造" } }
    assert_response :conflict
    assert_select "input[name=confirm_token]", count: 0

    get correct_admins_user_point_path(@user, @original)
    assert_response :ok
    assert_select "h1", text: "纠正积分"
    assert_select "#content form.card > .card-header > h2.card-title", count: 1, text: "纠正内容"
    assert_select "dd", text: "人工增加 100"
    assert_select "dt", text: "冻结积分"
    assert_select "dd", text: "人工扣减 -100"
    assert_select "dd", text: /first_operator/
    assert_select "textarea[required]#adjustment_remark"
    assert_select "#adjustment_amount, #adjustment_correction_id, input[name='adjustment[direction]']", count: 0
    form = field(:form_token)
    post_preview(form, remark: "  ")
    assert_response :unprocessable_content
    assert_select "#remark-error", text: "请填写纠正原因"
    [ { amount: 1 }, { direction: "manual_add" }, { correction_id: 99 } ].each do |tampering|
      post_preview(form, **tampering)
      assert_response :conflict
      assert_select "input[name=confirm_token]", count: 0
    end
    post_preview(form)
    assert_response :ok
    assert_select "dd", text: "重复补发"
    assert_select "button", text: /确认纠正/
    token = field(:confirm_token)
    assert_equal 100, @user.reload.points
    assert_equal 1, PointOperation.count
    hook = ->(*args) { raise ActiveRecord::RecordNotSaved if args.last[:sql].include?(%(INSERT INTO "logs")) }
    ActiveSupport::Notifications.subscribed(hook, "sql.active_record") { confirm(token) }
    assert_response :unprocessable_content
    assert_equal token, field(:confirm_token)
    assert_select "dd", text: "人工扣减 -100"
    assert_equal [ 100, 1, 1, 1 ], state
    2.times do
      confirm(token)
      assert_response :see_other
    end
    assert_equal [ 0, 2, 2, 2 ], state
    reversal = PointOperation.find_by!(reference: @original)
    assert_equal @original.id, Log.find_by!("details ->> 'operation_id' = ?", reversal.id.to_s).details["correction_id"]
    assert_equal @original.entries.sole.id, reversal.entries.sole.source_id
    assert_equal 100, @original.reload.amount
    get admins_user_points_path(@user, number: @original.id)
    assert_select "summary", text: /本笔到账 100 分，当前可用 0 分，人工扣减 100 分/
    assert_select "tbody tr", text: /已纠正.*已由操作 ##{reversal.id} 纠正/m
    assert_select "tbody a", text: "纠正", count: 0
    [ @original, reversal ].each do |operation|
      get correct_admins_user_point_path(@user, operation)
      assert_response :conflict
      assert_select "textarea", count: 0
    end
  end

  test "debit correction shown only for authorized user, actor visibility follows point logs" do
    debit = adjust(-50, actor: @peer)
    scope = correct_admins_user_point_path(@user, debit)
    get admins_user_points_path(@user)
    assert_select "a[href=?]", scope, text: "纠正"
    assert_select ".points-table .text-end", count: 0
    assert_select ".point-delta .text-danger", text: "-50"
    assert_select ".point-delta .text-success", text: "+100"
    refute_includes response.body, @peer.username
    get scope
    assert_select "dd", text: "人工增加 +50"
    assert_select "dt", text: "原经办人", count: 0
    form = field(:form_token)
    post_preview(form)
    token = field(:confirm_token)
    sign_in create_authorized_admin!(username: "owner")
    get scope
    assert_select "dd", text: /other_operator/
    confirm(token)
    assert_response :conflict

    sign_in create_authorized_admin!(username: "help", role: "customer_service")
    get admins_user_points_path(@user)
    assert_response :ok
    assert_select "a", text: "纠正", count: 0
    refute_includes response.body, @operator.username
    get scope
    assert_response :forbidden
    post_preview(form)
    assert_response :forbidden
    confirm(token)
    assert_response :forbidden

    sign_in @operator
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @other.id ]))
    get scope
    assert_response :not_found
    post_preview(form)
    assert_response :not_found
    confirm(token)
    assert_response :not_found
    assert_includes response.body, "不在当前授权范围内"
    assert_equal [ 50, 2, 2, 2 ], state
    grant.update!(settings: grant.settings.merge("user_ids" => [ @user.id ]))
    confirm(token)
    assert_response :see_other
    assert_equal [ 100, 3, 3, 3 ], state
    assert_equal 50, PointOperation.find_by!(reference: debit).amount
  end

  test "foreign, missing, stale, system, held, and expired requests fail closed" do
    get correct_admins_user_point_path(@other, @original)
    assert_response :conflict
    assert_select "textarea", count: 0
    get correct_admins_user_point_path(@user, "3bad")
    assert_response :conflict
    get correct_admins_user_point_path(@user, @original)
    form = field(:form_token)
    post preview_admins_user_points_path(@other), params: { form_token: form, adjustment: { remark: "跨用户" } }
    assert_response :conflict
    post_preview(form)
    token = field(:confirm_token)
    post admins_user_points_path(@other), params: { confirm_token: token }
    assert_response :conflict
    confirm(token + "x")
    assert_response :conflict
    travel 16.minutes do
      confirm(token)
      assert_response :conflict
      assert_includes response.body, "已过期"
    end
    grant = @ledger.grant!(key: "event", number: "90001", amount: 20, source: "service", remark: "完单赠分")
    hold = @ledger.hold!(key: "hold", number: "90002", amount: 30, source: "service", deadline: 1.hour.from_now)
    [ grant, hold ].each do |op|
      get correct_admins_user_point_path(@user, op)
      assert_response :conflict
      assert_select "textarea", count: 0
    end
    get admins_user_points_path(@user)
    assert_select "tbody a", text: "纠正", count: 0
    assert_select "tbody .point-delta", text: "30"
    assert_select "tbody .point-balance", text: /未变/
    assert_select "details summary", text: /等待付款，已冻结 30 分/
    get correct_admins_user_point_path(@user, @original)
    assert_response :conflict
    assert_includes response.body, "可用积分不足"
    post_preview(form)
    assert_response :conflict
    confirm(token)
    assert_response :conflict
    assert_includes response.body, "可用积分不足"
    assert_equal [ 120, 3, 2, 1 ], state
    assert_equal 0, @other.reload.points
  end

  test "another signed confirmation reports the winning correction and does not create a second one" do
    first, second = 2.times.map do
      get correct_admins_user_point_path(@user, @original)
      post_preview(field(:form_token))
      field(:confirm_token)
    end
    confirm(first)
    assert_response :see_other
    confirm(second)
    assert_response :conflict
    assert_includes response.body, "该笔已纠正"
    assert_select "form input[name=confirm_token], #adjustment_amount", count: 0
    assert_equal [ 0, 2, 2, 2 ], state
  end

  test "list and user context survive pagination, cancel, preview and redirect" do
    20.times { adjust(1) }
    back = { page: "3", status: "active", q: "积分" }
    context = { kind: "manual_add", page: "2", back: back }
    list = admins_user_points_path(@user, context)
    get list
    assert_select "a[href=?]", admins_user_path(@user, back)
    assert_select "tbody tr", count: 1
    assert_select "a[href=?]", new_admins_user_point_path(@user, context)
    assert_select "a[href=?]", correct_admins_user_point_path(@user, @original, context)
    get correct_admins_user_point_path(@user, @original, context)
    assert_select "a[href=?]", list, count: 2
    assert_select "form[action=?]", preview_admins_user_points_path(@user, context)
    post preview_admins_user_points_path(@user, context), params: { form_token: field(:form_token), adjustment: { remark: "撤销" } }
    assert_select "form[action=?]", list
    assert_select "a[href=?]", list, count: 2
    post list, params: { confirm_token: field(:confirm_token) }
    assert_redirected_to list
    follow_redirect!
    assert_select "tbody tr", text: /已纠正/
    assert_select "a[href=?]", admins_user_path(@user, back)
    assert_equal 20, @user.reload.points
  end

  private

  def adjust(amount, actor: @operator)
    @ledger.adjust!(actor: actor, key: SecureRandom.uuid, direction: amount.positive? ? "manual_add" : "manual_sub",
      amount: amount.abs, remark: "核实补发", revision: Points::Book.read(@user).revision(Points::Settings.current))
  end

  def field(key) = css_select("input[name='#{key}']").sole["value"]

  def post_preview(form, **params)
    post preview_admins_user_points_path(@user), params: { form_token: form, adjustment: { remark: "重复补发" }.merge(params) }
  end

  def confirm(token)
    post admins_user_points_path(@user), params: { confirm_token: token }
  end

  def state
    [ @user.reload.points, PointOperation.count, PointEntry.count, Log.where(action: "points.adjust").count ]
  end
end
