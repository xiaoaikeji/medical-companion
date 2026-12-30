require "test_helper"
require_relative "../support/wechat_http_test"

class PeizhenPointsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include WechatHttpTest

  setup do
    assert_equal PeizhenPoints, Points.policy
    @operator = create_authorized_admin!(username: "points_operator", role: "operator")
    @support = create_authorized_admin!(username: "points_support", role: "customer_service")
    @owner = create_authorized_admin!(username: "points_owner")
    @user = User.create!(platform: "wechat", nickname: "测试用户")
    @other = User.create!(platform: "douyin", nickname: @user.nickname)
    [ @user, @other ].each { |who| who.verify_mobile!("10000000123") }
    sign_in @operator
  end

  test "trusted login across two apps, source filters, same mobile isolation and support restrictions" do
    install_wechat_stubs
    apps = { "alpha" => "小艾陪诊", "beta" => "安心就医助手" }.map do |appid, nickname|
      App.create!(provider: "wechat", appid: appid, nickname: nickname, status: "active", appsecret: SecureRandom.hex)
    end
    confirm_platform!(*apps)
    Setting.create!(key: "wechat", settings: { unionid_app_groups: [ apps.map(&:appid) ] })
    first = UserApp.create!(app: apps.first, user: @user, openid: "open-a", unionid: "shared")
    @stubs.get("/sns/jscode2session") { response_for(openid: "open-b", unionid: first.unionid, session_key: "fixture") }
    post api_mini_program_session_path(apps.last.appid), params: { code: SecureRandom.hex }, as: :json
    assert_response :created
    assert_equal @user, UserApp.for_app(apps.last).sole.user
    apps.each_with_index do |app, i|
      2.times { PeizhenPoints.completed!(buyer: @user, app: app, number: "10000000000#{i}", net_cents: 10_000 * (i + 1)) }
    end
    sign_in @support
    apps.each do |app|
      get admins_user_path(@user, app_id: app.id)
      assert_response :ok
      assert_select "a", text: "积分明细"
      get admins_user_points_path(@user, back: { app_id: app.id })
      assert_response :ok
      assert_select "dd", text: "300", count: 2
      assert_select "tbody tr", count: 2
      assert_select "a", text: "调整积分", count: 0
      apps.each do |origin|
        assert_select "nav[aria-label=来源应用] a[href=?]", admins_user_points_path(@user, origin: origin.appid, back: { app_id: app.id }), text: origin.nickname
        assert_select ".point-origin[tabindex='0'][data-bs-trigger='hover focus click'][title*=?]", origin.appid, text: origin.nickname, count: 1
      end
      assert_select "tbody, nav[aria-label=来源应用]", text: /alpha|beta/, count: 0
      get admins_user_points_path(@user, origin: app.appid)
      assert_select "dd", text: "300", count: 2
      assert_select "tbody tr", count: 1
      assert_select "tbody tr", text: /#{app.nickname}/
      assert_select "nav[aria-label=来源应用] a.active[aria-current=page]", text: app.nickname
      refute_includes response.body, @user.mobile
    end
    get admins_user_points_path(@other)
    assert_select "dd", text: "0", count: 3
    assert_equal 0, @other.reload.points
    get new_admins_user_point_path(@user)
    assert_response :forbidden
    post preview_admins_user_points_path(@user), params: { adjustment: { amount: 3 } }
    assert_response :forbidden
    post admins_user_points_path(@user), params: { amount: 99, direction: "manual_sub" }, headers: { "Accept" => "*/*" }
    assert_response :forbidden
    post admins_user_points_path(@user), params: { amount: 99, direction: "manual_sub" }, as: :json
    assert_response :forbidden
    patch admins_point_settings_path, params: { point_settings: { valid_days: 0 } }
    assert_response :forbidden
    assert_equal [ 300, 2, 0 ], state
    sign_in @operator
    token = preview
    2.times { submit(token) }
    assert_equal [ 400, 3, 1 ], state
    apps.each do |app|
      get admins_user_points_path(@user, origin: app.appid)
      assert_select "dd", text: "400", count: 2
    end
    puts "verified WeChat A+B: 100+200; duplicate adjustment -> #{state.inspect}; separate account=#{@other.reload.points}"
  ensure
    remove_wechat_stubs
  end

  test "source labels respect application scope and distinguish matching or missing names" do
    first, second = %w[wx-one wx-two].map do |appid|
      app = App.create!(provider: "wechat", appid: appid, nickname: "同名陪诊")
      UserApp.create!(app: app, user: @user, openid: "person")
      PeizhenPoints.completed!(buyer: @user, app: app, number: "order-#{app.id}", net_cents: 1000)
      app
    end
    App.create!(provider: "douyin", appid: first.appid, nickname: "其他平台")
    get admins_user_points_path(@user)
    assert_select "nav[aria-label=来源应用] a[href=?]", admins_user_points_path(@user, origin: first.appid), text: "同名陪诊（1）"
    assert_select "nav[aria-label=来源应用] a[href=?]", admins_user_points_path(@user, origin: second.appid), text: "同名陪诊（2）"
    assert_select ".point-origin", text: "同名陪诊（2）"
    refute_includes response.body, "其他平台"

    first.update!(nickname: nil)
    second.update!(nickname: "其他团队的名称")
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ first.id ]))
    get admins_user_points_path(@user)
    assert_select "tbody tr", count: 2
    assert_select ".point-origin", text: /微信小程序/, count: 2
    assert_select "tbody, nav[aria-label=来源应用]", text: /wx-one|wx-two/, count: 0
    refute_includes response.body, "其他团队的名称"
  end

  test "filtered holds show their final outcome without losing the original allocations" do
    ledger = Points::Ledger.new(@user)
    grants = [ 70, 90 ].map do |amount|
      ledger.grant!(key: "grant-#{amount}", source: "service", number: "g#{amount}", amount: amount, remark: "完单赠分")
    end
    paid, closed, pending = [ 120, 15, 5 ].map do |amount|
      ledger.hold!(key: "hold-#{amount}", source: "service", number: "h#{amount}", amount: amount, deadline: 1.hour.from_now)
    end
    spend = ledger.settle!(key: "spend", hold: paid, outcome: :paid, paid_at: Time.current)
    release = ledger.settle!(key: "release", hold: closed, outcome: :closed)

    get admins_user_points_path(@user, kind: "hold")
    assert_response :ok
    assert_select "tbody tr", count: 3
    refute_match(/占用|预留|待确认|已结清/, response.body)
    assert_select "dt", text: "冻结积分"
    assert_select "nav[aria-label=变动类型] a.active", text: "冻结"
    assert_select "nav[aria-label=变动类型] a[href=?]", admins_user_points_path(@user, kind: "release"), text: "解冻"
    assert_select ".point-reason", text: /下单冻结积分/, count: 3
    assert_select ".point-kind", text: /冻结中/, count: 1
    assert_select ".point-kind", text: /已抵扣/, count: 1
    assert_select ".point-kind", text: /已解冻/, count: 1
    assert_select "summary", text: /等待付款，已冻结 5 分/
    assert_select "summary", text: /付款成功，已扣除 120 分（见 ##{spend.id}）/
    assert_select "summary", text: /订单关闭，已解冻 15 分（见 ##{release.id}）/
    assert_select "details", text: /对应的抵扣记录 ##{spend.id}/
    assert_select "details", text: /涉及 2 笔入账/
    assert_select "details", text: /对应的解冻记录 ##{release.id}/
    grants.zip([ 70, 50 ]).each do |op, amount|
      assert_select "details div", text: /入账批次 ##{op.entries.sole.id} · 当时冻结 #{amount} 分/
    end
    assert_equal "待确认", paid.reload.remark
    assert_equal [ pending.id ], Points::Book.read(@user).holds.keys
    assert_equal 40, @user.reload.points

    get admins_user_points_path(@user, kind: "spend")
    assert_select "summary", text: /订单支付使用 120 分/
    assert_select "details", text: /对应的冻结记录 ##{paid.id}/
    spend.entries.each { |entry| assert_select "details", text: /抵扣明细 ##{entry.id}/ }
  end

  test "filtered credits show current usage and keep the original amount and remaining points" do
    ledger = Points::Ledger.new(@user)
    grant = ledger.grant!(key: "first", source: "service", number: "a", amount: 268, remark: "完单赠分")
    ledger.grant!(key: "next", source: "service", number: "b", amount: 158, remark: "完单赠分")
    hold = ledger.hold!(key: "order", source: "service", number: "c", amount: 120, deadline: 1.hour.from_now)
    spend = ledger.settle!(key: "pay", hold: hold, outcome: :paid, paid_at: Time.current)
    ledger.return!(key: "refund", spend: spend, number: "d", amount: 40, responsibility: :user, remark: "退款")
    ledger.hold!(key: "pending", source: "service", number: "e", amount: 100, deadline: 1.hour.from_now)

    get admins_user_points_path(@user, kind: "grant")
    assert_select "tbody tr", count: 2
    assert_select "summary.text-wrap", text: /本笔到账 268 分，其中 48 分可用，已用 120 分，冻结 100 分/
    assert_select ".point-kind .badge.bg-green-lt", text: "消费赠分", count: 2
    assert_select "details", text: /入账批次 ##{grant.entries.sole.id} · 到账 268 分 · 剩余 148 分（含冻结 100 分）/
    assert_select "summary", text: /本笔 158 分全部可用/
    assert_select "dd", text: "246"
    assert_select "dd", text: "346"
    get admins_user_points_path(@user, kind: "return")
    assert_select "summary", text: /已退回 40 分/
    assert_select "details", text: /本笔 40 分全部可用/
    assert_select "details", text: /退回自抵扣明细 ##{spend.entries.sole.id}/
  end

  test "unresolved freezes survive expiry and unfreezing never makes expired points usable" do
    ledger = Points::Ledger.new(@user)
    ledger.grant!(key: "award", source: "service", number: "a", amount: 100, days: 1, remark: "完单赠分")
    hold = ledger.hold!(key: "order", source: "service", number: "b", amount: 60, deadline: 1.hour.from_now)
    travel 2.days
    get admins_user_points_path(@user)
    assert_select "summary", text: /支付结果待核实，仍冻结 60 分/
    assert_select "summary", text: /本笔到账 100 分，当前可用 0 分，已到期 40 分，冻结 60 分/
    ledger.settle!(key: "close", hold: hold, outcome: :closed)
    get admins_user_points_path(@user)
    assert_select "summary", text: /本笔到账 100 分，当前可用 0 分，已到期 100 分/
    assert_select "summary", text: /解冻后，60 分已到期/
    refute_match(/占用|预留|尚未使用|等待付款/, response.body)
  end

  test "recovery follows actual deductions and repaying points is not a purchase" do
    ledger = Points::Ledger.new(@user)
    grant = ledger.grant!(key: "award", source: "service", number: "a", amount: 100, remark: "完单赠分")
    hold = ledger.hold!(key: "order", source: "service", number: "b", amount: 100, deadline: 1.hour.from_now)
    ledger.settle!(key: "pay", hold: hold, outcome: :paid, paid_at: Time.current)
    ledger.grant!(key: "other", source: "service", number: "c", amount: 20, remark: "完单赠分")
    ledger.revoke!(key: "refund", grant: grant, number: "d", amount: 100, remark: "退款追回")
    ledger.grant!(key: "new", source: "service", number: "e", amount: 90, remark: "完单赠分")
    get admins_user_points_path(@user, kind: "grant")
    assert_select "summary", text: /本笔到账 100 分，当前可用 0 分，已用 100 分/
    assert_select "summary", text: /本笔到账 20 分，当前可用 0 分，已追回 20 分/
    assert_select "summary", text: /本笔到账 90 分，其中 10 分可用，抵扣欠分 80 分/
  end

  test "signed preview binds target, operator, account and expiry" do
    token = preview
    assert_empty PointEntry.all
    post admins_user_points_path(@other), params: { confirm_token: token }
    assert_response :conflict
    sign_in @owner
    post admins_user_points_path(@user), params: { confirm_token: token }
    assert_response :conflict
    sign_in @operator
    travel 16.minutes do
      post admins_user_points_path(@user), params: { confirm_token: token }
      assert_response :conflict
    end
    assert_equal [ 0, 0, 0 ], state
    assert_equal 0, @other.reload.points
    submit(preview)
    assert_equal [ 100, 1, 1 ], state
    post admins_user_points_path(@user), params: { confirm_token: token }
    assert_response :conflict
    assert_equal [ 100, 1, 1 ], state
    get new_admins_user_point_path(@user)
    post preview_admins_user_points_path(@user), params: { form_token: field(:form_token),
      adjustment: { direction: "manual_sub", amount: "101", remark: "不可扣负" } }
    assert_response :unprocessable_content
    assert_select "#amount-error", text: "可用数量不足"
  end

  test "legacy scope can read authorized targets, direct links and old forms recheck revocation" do
    app = App.create!(provider: "wechat", appid: "limited", status: "active")
    UserApp.create!(app: app, user: @user, openid: "visible")
    submit(preview)
    log = Log.find_by!(action: "points.adjust")
    get admins_operation_log_path(log)
    assert_response :success
    assert_select "a[href=?]", admins_user_points_path(@user)
    assert_select "dt", text: "操作编号"
    assert_equal @operator.id, log.actor_id
    assert_equal @user.id, log.target_id
    assert_equal [ @user.point_entries.sole.id ], log.details["entry_ids"]
    peer = create_authorized_admin!(username: "second_operator", role: "operator")
    [ peer, @support ].each do |admin|
      sign_in admin
      get admins_operation_logs_path(operation: "points.adjust")
      assert_select "tbody tr", count: 0
      get admins_operation_log_path(log)
      assert_response :not_found
    end
    sign_in @owner
    get admins_operation_log_path(log)
    assert_response :ok
    sign_in @operator
    token = preview
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ app.id ]))
    get admins_user_points_path(@user)
    assert_response :ok
    get admins_user_points_path(@other)
    assert_response :not_found
    get admins_point_settings_path
    assert_response :forbidden
    grant.update!(settings: grant.settings.merge("user_ids" => []))
    post admins_user_points_path(@user), params: { confirm_token: token }
    assert_response :not_found
    get admins_user_points_path(@user)
    assert_response :not_found
    get admins_operation_log_path(log)
    assert_response :not_found
    get admins_operation_logs_path(operation: "points.adjust")
    assert_select "tbody tr", count: 0
    assert_equal [ 100, 1, 1 ], state
  end

  test "daily and permanent rules affect only new lots and invalidate outstanding previews" do
    submit(preview)
    first = @user.point_entries.sole
    assert_in_delta 365.days.to_i, first.expires_at - first.created_at, 1
    original = first.expires_at
    pending = preview
    get admins_point_settings_path
    data = { revision: field("point_settings[revision]"), valid_days: "1", reason: "临时活动" }
    patch admins_point_settings_path, params: { point_settings: data }
    assert_response :see_other
    follow_redirect!
    assert_select "input[name='point_settings[valid_days]'][value='1']"
    post admins_user_points_path(@user), params: { confirm_token: pending }
    assert_response :conflict
    submit(preview)
    second = @user.point_entries.order(:id).last
    patch admins_point_settings_path, params: { point_settings: data.merge(valid_days: "0") }
    assert_response :conflict
    get admins_point_settings_path
    patch admins_point_settings_path, params: { point_settings: data.merge(valid_days: "0", revision: field("point_settings[revision]")) }
    assert_response :see_other
    submit(preview)
    assert_nil @user.point_entries.order(:id).last.expires_at
    assert_equal original, first.reload.expires_at
    travel 2.days do
      2.times { PointExpiryWorker.new.perform }
      assert_equal 200, @user.reload.points
      assert_equal second.id, PointEntry.where(kind: "expire").sole.source_id
    end
    assert_equal 2, Log.where(action: "points.configure").count
  end

  test "entry and audit errors leave no residue, retry from original confirmation only once" do
    %w[points logs].each_with_index do |table, i|
      token = preview
      hook = ->(*args) { raise ActiveRecord::RecordNotSaved if args.last[:sql].include?(%(INSERT INTO "#{table}")) }
      ActiveSupport::Notifications.subscribed(hook, "sql.active_record") do
        post admins_user_points_path(@user), params: { confirm_token: token }
      end
      assert_response :unprocessable_content
      assert_equal token, field(:confirm_token)
      assert_includes response.body, "保存失败"
      assert_equal [ i * 100, i, i ], state
      assert_equal i, Points::Book.read(@user).batches.size
      2.times { submit(token) }
      assert_equal [ (i + 1) * 100, i + 1, i + 1 ], state
    end
  end

  test "expired redemption period is a separate versioned rule, with no change to coupon reissue" do
    sign_in @operator
    get admins_point_settings_path
    assert_response :success
    assert_select "#point_settings_expired_point_days[value='7']"
    assert_not Setting.exists?(key: "marketing")
    row = Setting.create!(key: "marketing", settings: { "reissue_days" => 13, "other" => "kept" })
    args = { valid_days: "365", revision: field("point_settings[revision]") }
    [ "", "0", "-1", "1.5", "100000" ].each do |bad|
      patch admins_point_settings_path, params: { point_settings: args.merge(expired_point_days: bad) }
      assert_response :unprocessable_content
      assert_select "#point_settings_expired_point_days[aria-invalid=true]"
    end
    assert_no_difference -> { Log.where(action: "points.configure").count } do
      patch admins_point_settings_path, params: { point_settings: args.merge(expired_point_days: "7") }
      assert_response :see_other
    end
    assert_not row.reload.settings.key?("expired_point_days")
    patch admins_point_settings_path, params: { point_settings: args.merge(expired_point_days: "11") }
    assert_response :see_other
    assert_equal [ 13, "kept", 11 ], row.reload.settings.values_at("reissue_days", "other", "expired_point_days")
    log = Log.where(action: "points.configure").sole
    assert_equal [ 7, 11 ], %w[before after].map { |side| log.details.dig(side, "expired_point_days") }
    get admins_operation_log_path(log)
    assert_response :success
    assert_includes response.body, "7 → 11"
    patch admins_point_settings_path, params: { point_settings: args.merge(expired_point_days: "6") }
    assert_response :conflict
    get admins_point_settings_path
    assert_select "#point_settings_expired_point_days[value='11']"
    args.merge!(revision: field("point_settings[revision]"), valid_days: "180")
    patch admins_point_settings_path, params: { point_settings: args }
    assert_response :see_other
    assert_equal 11, row.reload.settings["expired_point_days"]
    sign_in @support
    patch admins_point_settings_path, params: { point_settings: args.merge(expired_point_days: "4") }
    assert_response :forbidden
    assert_equal 11, row.reload.settings["expired_point_days"]
  end

  test "a failed points audit rolls back the shared marketing value and points revision together" do
    marketing = Setting.create!(key: "marketing", settings: { "reissue_days" => 14 })
    config = Points::Settings.current
    config.expired_point_days = "9"
    fail_audit = ->(entry) { raise "audit" if entry.action == "points.configure" }
    begin
      Log.set_callback(:create, :before, fail_audit)
      assert_raises(RuntimeError) { config.save!(@operator) }
    ensure
      Log.skip_callback(:create, :before, fail_audit)
    end
    assert_equal({ "reissue_days" => 14 }, marketing.reload.settings)
    assert_equal config.revision, Points::Settings.current.revision
    assert_not Log.exists?(action: "points.configure")
  end

  test "a new period affects future expired refunds but not the first user extension" do
    ledger = Points::Ledger.new(@user)
    ledger.grant!(key: "award", source: "service", number: "a", amount: 100, days: 1, remark: "完单赠分")
    hold = ledger.hold!(key: "order", source: "service", number: "b", amount: 100, deadline: 1.hour.from_now)
    spend = ledger.settle!(key: "spend", hold: hold, outcome: :paid, paid_at: Time.current)
    refund = lambda do |key, who|
      ledger.return!(key: key, spend: spend, number: key, amount: 30, responsibility: who, remark: "退款").entries.sole
    end
    travel 2.days
    first = refund.call("first", :user)
    assert_in_delta 7.days.to_i, first.expires_at - Time.current, 1
    travel 1.day
    sign_in @operator
    get admins_point_settings_path
    patch admins_point_settings_path, params: { point_settings: { valid_days: "365", expired_point_days: "12",
      revision: field("point_settings[revision]") } }
    assert_response :see_other
    assert_equal first.expires_at, refund.call("second", :user).expires_at
    assert_in_delta 12.days.to_i, refund.call("third", :platform).expires_at - Time.current, 1
  end

  private

  def state
    [ @user.reload.points, @user.point_entries.count, Log.where(action: "points.adjust", target_id: @user.id).count ]
  end

  def field(name) = css_select("input[name='#{name}']").first["value"]

  def preview
    get new_admins_user_point_path(@user)
    assert_response :ok
    post preview_admins_user_points_path(@user), params: { form_token: field(:form_token),
      adjustment: { amount: "100", direction: "manual_add", remark: "补偿" } }
    assert_response :ok
    assert_select "dt", text: "调整后"
    field(:confirm_token)
  end

  def submit(token)
    post admins_user_points_path(@user), params: { confirm_token: token }
    assert_response :see_other
    follow_redirect!
    assert_response :ok
  end
end
