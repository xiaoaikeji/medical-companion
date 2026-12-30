require "test_helper"
require_relative "../support/marketing_setup"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol appointment_service].each do |file|
  require_relative "../support/#{file}"
end

class MarketingAdminTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include MarketingSetup

  setup do
    setup_marketing("product")
    @access = Admins::UserAccess.policy
    sign_in @actor
  end

  teardown do
    Admins::UserAccess.policy = @access
    restore_marketing
  end

  test "marketing tabs retain the integration settings card header and put guidance on fields" do
    [
      [ admins_point_settings_path, "成长值", "成长值有效期", "有效期", "point_settings_revision" ],
      [ admins_membership_settings_path, "会员", "会员升级", "自动升级依据", "membership_version" ],
      [ admins_marketing_settings_path("coupon"), "优惠券", "优惠券有效期", "领券后默认有效期", "defaults_version" ],
      [ admins_marketing_settings_path("plan"), "套餐", "套餐有效期", "套餐默认有效期", "defaults_version" ]
    ].each do |path, name, heading, field, version|
      get path
      assert_response :ok
      assert_select "h1", text: "#{name}设置"
      assert_select "nav[aria-label=营销设置] a.active", text: "#{name}设置"
      assert_select "#upgrade-policy, [role=switch], [data-rule-summary]", count: 0
      assert_select "form.settings-sheet" do
        assert_select ".card-header", count: 1, text: heading
        assert_select ".card-header > h2.card-title", count: 1, text: heading
        assert_select ".card-header + .card-body + .card-footer", count: 1
        assert_select "p.text-secondary, .form-hint", count: 0
        assert_select "input##{version}[type=hidden]", count: 1
        assert_select ".settings-row .form-label", text: field
        assert_select "button[aria-label=?][data-bs-trigger=?]", "查看#{field}说明", "hover focus click"
        assert_select ".card-footer .justify-content-center button[type=submit]", count: 1
        next unless version == "defaults_version"

        assert_select ".input-group-text", text: "天"
        assert_select "#defaults_days[placeholder=?]", "留空不预填"
        help = css_select("button[aria-label=查看#{field}说明]").sole["title"]
        assert_includes help, "新建"
        assert_includes help, "已有"
        assert_includes help, (name == "优惠券" ? "固定日期" : "首次核销")
      end
    end
    get new_admins_membership_level_path
    assert_select "form.card p.text-secondary:not([data-empty])", count: 0
    assert_select "button[aria-label=查看适用范围说明][title*='自定义优惠']"
  end

  test "actions have icons and return links preserve the list context" do
    row = offer("coupon")
    get admins_offers_path("coupon")
    assert_select ".page-header .btn-primary svg.icon"
    assert_select ".marketing-actions .btn svg.icon", count: 4
    assert_select "#status_marketing_offer_#{row.id} .btn-outline-warning svg.icon"
    assert_select ".marketing-actions [data-bs-target=?] svg.icon", "#issue-#{row.id}"
    %w[collapsed expanded].each do |state|
      assert_select "[data-record-toggle] [data-collapse-label=?] svg.icon", state
    end

    get admins_user_path(@user)
    assert_select "#benefits a.btn svg.icon", count: 4
    filters = { q: "春季", page: 2 }
    get edit_admins_offer_path("coupon", row, filters)
    path = admins_offers_path("coupon", filters)
    assert_select ".page-header a[href=?] svg.icon", path
    assert_select ".card-footer a[href=?] svg.icon", path
    assert_select ".card-footer button[type=submit] svg.icon"
  end

  test "every marketing form uses themed selectors, including nested project filters" do
    [ new_admins_offer_path("coupon"), new_admins_offer_path("plan"), new_admins_membership_level_path ].each do |path|
      get path
      assert_response :ok
      assert_select "script[src*='enhanced_select']", count: 1
      assert_select "select[data-category-filter][data-enhanced-select]"
      assert_select "form.card select:not([data-enhanced-select])", count: 0
    end
  end

  test "eight lists and four settings stay separate and follow module switches" do
    get admins_marketing_settings_path("coupon")
    assert_response :ok
    assert_equal %w[成长值账户 成长值流水 会员等级 会员名单 发券活动 领券记录 套餐方案 购卡记录 营销设置],
      css_select("#sidebar-menu .dropdown-menu.show a").map { |a| a.text.strip }
    assert_select "nav[aria-label=营销设置] a", count: 4
    assert_select "nav[aria-label=营销设置] a.active", text: "优惠券设置"
    assert_select "#sidebar-menu a.active", text: "营销设置"
    Marketing.plans = nil
    Points.policy = Memberships.policy = nil
    get admins_offers_path("coupon")
    assert_select "#sidebar-menu a", text: "套餐方案", count: 0
    assert_select "#sidebar-menu a[href=?]", admins_marketing_settings_path("coupon"), text: "营销设置"
    get admins_benefits_path("plan")
    assert_response :not_found
    get admins_user_path(@user)
    assert_select "#benefits a", count: 1
    Marketing.coupons = nil
    get admins_user_path(@user)
    assert_select "#benefits", count: 0
    get admins_marketing_settings_path("coupon")
    assert_response :not_found
    post admins_offers_path("coupon"), params: { offer: coupon_fields }
    assert_response :not_found
    assert_empty MarketingOffer.all
  end

  %w[coupon plan].each do |kind|
    test "#{kind} new defaults, invalid save, list, update, reset and audit" do
      attrs = kind == "plan" ? plan_fields : coupon_fields
      path = admins_marketing_settings_path(kind)
      input = { days: "28", version: "0" }
      patch path, params: { defaults: input.merge(days: "-1") }
      assert_response :unprocessable_content
      assert_select ".nav-tabs a.active", text: "#{Marketing.label(kind)}设置"
      patch path, params: { defaults: input }
      assert_redirected_to path
      assert_equal "已保存#{Marketing.label(kind)}设置", flash[:notice]
      patch path, params: { defaults: input }
      assert_response :unprocessable_content
      get new_admins_offer_path(kind)
      assert_select "#offer_days[value='28']"
      post admins_offers_path(kind), params: { offer: attrs.merge(stock: "0") }
      assert_response :unprocessable_content
      assert_empty MarketingOffer.all
      post admins_offers_path(kind), params: { offer: attrs }
      assert_response :see_other
      row = MarketingOffer.sole
      get admins_offers_path(kind, q: row.name)
      assert_select "tbody tr", count: 1
      assert_select "a", text: "重置筛选"
      get edit_admins_offer_path(kind, row)
      assert_select "#offer_days[value=?]", attrs[:days]
      patch admins_offer_path(kind, row, q: row.name), params: { offer: attrs.merge(enabled: "0") }
      assert_redirected_to admins_offers_path(kind, q: row.name)
      refute row.reload.enabled
      log = Log.where(action: "#{kind}.manage").last
      get admins_operation_log_path(log)
      assert_response :ok
      assert_not log.details.key?("reason")
      assert_includes response.body, "版本"
      assert_not_includes response.body, "首发"
      reset!
      viewer = Admin.create!(username: "viewer", role: "customer_service")
      sign_in viewer
      get admins_operation_log_path(log)
      assert_response :not_found
      sign_in viewer
      patch admins_offer_path(kind, row), params: { offer: attrs }
      assert_response :forbidden
      patch path, params: { defaults: input }
      assert_response :forbidden
      assert_equal 1, Marketing::Configuration.current(kind)["version"]
    end
  end

  test "recipient picker only lists active authorized accounts for manual issue" do
    row = offer("coupon")
    url = recipients_admins_offer_path("coupon", row)
    get admins_offers_path("coupon")
    assert_select "#issue-#{row.id} select[data-user-options=?][required]", url
    assert_select "#issue-#{row.id} button[data-admin-submit] svg path[d='M10 14l11 -11']"
    assert_select "input[name='issue[user_no]']", count: 0
    @other.update!(status: "disabled")
    get url
    assert_response :ok
    assert_includes response.parsed_body.pluck("value"), @user.user_no
    assert_not_includes response.parsed_body.pluck("value"), @other.user_no
    [ @user.nickname, @user.user_no ].each do |query|
      get url, params: { q: query }
      assert_equal [ { "text" => "小琳 · #{@user.user_no}", "value" => @user.user_no } ], response.parsed_body
    end
    other = User.create!(platform: "wechat", nickname: @user.nickname)
    get url, params: { q: @user.nickname }
    assert_equal [ other.user_no, @user.user_no ], response.parsed_body.pluck("value")
    get recipients_admins_offer_path("plan", offer("plan"))
    assert_response :forbidden
    row.update!(enabled: false)
    get url
    assert_response :forbidden
    row.update!(enabled: true)
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: [ @other.id ], fields: [] } }
    get url
    assert_response :forbidden
    assert_empty Coupon.all
  end

  test "issue dialog can be cancelled and long names and amounts are not cut off in lists" do
    name = "社区长期照护与门诊陪同联合公益关怀优惠券" * 3
    row = offer("coupon", name: name, discount: "1234567.89", minimum: "7654321.09", stock: "1000000")
    get admins_offers_path("coupon")
    assert_select "#issue-#{row.id}[data-action-dialog]" do
      assert_select "dt", text: "活动名称"
      assert_select "dd.text-break", text: name
      assert_select "dd", text: /765.*减.*123/
      assert_select ".modal-footer button[data-bs-dismiss=modal]", text: "取消"
      assert_select "input[name='issue[reason]'][required]"
    end
    assert_select "td.list-name-wide [data-list-text]", text: name
    assert_select "td.marketing-summary .d-inline-block", text: "减 1234567.89 元"
    assert_select "td.marketing-summary [data-list-text]", count: 0
    assert_select "td[data-label='已占 / 总量'] span.text-nowrap", text: "0 / 1000000"
    coupon = issue(row)
    get admins_benefits_path("coupon")
    assert_select "td[data-label=领取方式] .badge.bg-blue-lt", text: "主动领取"
    assert_select "td.marketing-summary .d-inline-block", text: "满 7654321.09 元"
    get admins_benefit_path("coupon", coupon)
    assert_select "#pass-payment dl > div:last-child dt", text: "有效期至"
    assert_select "#events .badge.bg-blue-lt", text: "主动领取"
  end
  test "replacement coupon links back to its original and unknown order numbers stay plain" do
    coupon = issue(offer("coupon"))
    args = { coupon: coupon, user: @user, number: "S-9" }
    Marketing::Coupons.hold!(**args, lines: [ { item: "P1", cents: 20_000 } ])
    Marketing::Coupons.settle!(**args, outcome: "paid")
    travel 11.days do
      Marketing::Coupons.return!(**args, refund: "R-9")
      patch adjust_admins_benefit_path("coupon", coupon), params: { adjustment: { number: "S-9", reason: "平台原因补发", deadline: 3.days.from_now.to_date.iso8601 } }
      assert_response :see_other
      get admins_benefit_path("coupon", Coupon.find_by!(replacement_for: coupon), state: "available")
      assert_select "#pass-payment a[href=?]", admins_benefit_path("coupon", coupon, state: "available"), text: "##{coupon.id}"
      get admins_benefit_path("coupon", coupon)
      assert_select "#events td[data-label=关联订单号].text-break", text: "S-9", minimum: 1
      assert_select "a[href^=?]", "/admins/orders/", text: "S-9", count: 0
    end
  end
  test "issued records share detail and scope with users, replay no-ops, revocation rejects old post" do
    row = offer("coupon")
    args = { issue: { user_no: @user.user_no, version: row.lock_version, number: "issue1", reason: "补发活动" } }
    assert_no_difference("Coupon.count") do
      post issue_admins_offer_path("coupon", row), params: { issue: args[:issue].merge(reason: "  ") }
    end
    2.times do
      post issue_admins_offer_path("coupon", row), params: args
      assert_response :see_other
    end
    coupon = Coupon.sole
    assert_equal 1, Log.where(action: "coupon.issue").count
    get admins_user_path(@user, q: "小琳", page: 2)
    get css_select("#benefits a").find { |a| a.text.strip == "持有优惠券" }["href"]
    assert_select "tbody tr", count: 1
    origin = request.fullpath
    get css_select("tbody a").sole["href"]
    assert_select "a[href=?]", origin
    assert_equal admins_benefit_path("coupon", coupon), request.path
    assert_select "#events td[data-label=经办人]", text: /market_manager/
    assert_select "#events td[data-label=操作原因]", text: "补发活动"
    sign_in create_authorized_admin!(username: "records_reader", role: "customer_service")
    get admins_benefit_path("coupon", coupon)
    assert_response :ok
    assert_select "#events td[data-label=经办人]", count: 0
    refute_includes response.body, "补发活动"
    sign_in @actor
    get admins_benefits_path("coupon")
    assert_equal admins_benefit_path("coupon", coupon), css_select("tbody a").sole["href"]
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: [ @other.id ], fields: [] } }
    get admins_benefit_path("coupon", coupon)
    assert_response :not_found
    post issue_admins_offer_path("coupon", row), params: args
    assert_response :forbidden
    assert_equal 1, Coupon.count
  end

  test "only an expired returned coupon offers the send action" do
    coupon = issue(offer("coupon"))
    get admins_benefit_path("coupon", coupon)
    assert_select "form[action*=adjust]", count: 0
    Marketing::Coupons.hold!(coupon: coupon, user: @user, number: "S-1", lines: [ { item: "P1", cents: 20_000 } ])
    Marketing::Coupons.settle!(coupon: coupon, user: @user, number: "S-1", outcome: "paid")
    travel 11.days do
      Marketing::Coupons.return!(coupon: coupon, user: @user, number: "S-1", refund: "R-1")
      get admins_benefit_path("coupon", coupon)
      assert_select "form[action*=adjust] > .card-header h2.card-title", text: "补发优惠券"
      assert_select "button[data-admin-submit]", text: "确认补券" do
        assert_select "svg path[d='M10 14l11 -11']"
      end
    end
  end

  test "coupon events distinguish release, use and return with the original order and refund" do
    coupon = issue(offer("coupon"))
    [ "closed", "paid" ].each do |outcome|
      number = "S-#{outcome}"
      Marketing::Coupons.hold!(coupon: coupon, user: @user, number: number, lines: [ { item: "P1", cents: 20_000 } ])
      Marketing::Coupons.settle!(coupon: coupon, user: @user, number: number, outcome: outcome)
    end
    Marketing::Coupons.return!(coupon: coupon, user: @user, number: "S-paid", refund: "R-101")
    get admins_benefit_path("coupon", coupon)
    assert_select "table[aria-label=权益变动记录]" do
      assert_select "th:first-child", text: "ID"
      assert_select "th:last-child", text: "操作时间"
      assert_select "tbody tr:first-child" do
        assert_select "td:nth-child(2)", text: "返券"
        assert_select "td[data-label=关联订单号]", text: "S-paid"
        assert_select "td[data-label=退款单号]", text: "R-101"
      end
      assert_select "td:nth-child(2)", text: "核销"
      assert_select "td:nth-child(2)", text: "释放"
    end
  end

  test "event pagination keeps the list page and original claim in context" do
    coupon = issue(offer("coupon"), "claim-201")
    10.times do |i|
      args = { coupon: coupon, user: @user, number: "order-#{i}" }
      Marketing::Coupons.hold!(**args, lines: [ { item: "P1", cents: 20_000 } ])
      Marketing::Coupons.settle!(**args, outcome: "closed")
    end
    get admins_benefit_path("coupon", coupon, page: 2, q: "小琳")
    assert_select "#events tbody tr", count: 20
    assert_includes response.body, "claim-201"
    get css_select("#events a").find { |a| a.text == "下一页" }["href"]
    assert_select "#events tbody tr", count: 1
    assert_select "#events tbody td:nth-child(2)", text: "主动领取"
    assert_select "a[href=?]", admins_benefits_path("coupon", page: 2, q: "小琳"), text: "返回列表"
  end

  test "closing points hides the coupon option without changing its saved stacking rule" do
    row = offer("coupon", points: "1")
    get edit_admins_offer_path("coupon", row)
    assert_select "#offer_points_1[checked]"
    Points.policy = nil
    get edit_admins_offer_path("coupon", row)
    assert_select "#offer_points", count: 0
    patch admins_offer_path("coupon", row), params: { offer: coupon_fields.merge(points: "0") }
    assert_response :see_other
    assert row.reload.terms["points"]
  end

  test "source is only a filter and app revocation masks old business references" do
    app = App.create!(provider: "wechat", appid: "second", nickname: "商城", status: "active", appsecret: SecureRandom.hex)
    UserApp.create!(user: @user, app: app, openid: "same")
    row = offer("coupon")
    coupon = Marketing::Coupons.issue!(offer: row, user: @user, app: @origin_app, number: "Direct", source: "claim")
    Marketing::Coupons.issue!(offer: row, user: @user, app: app, number: "App2", source: "claim")
    Marketing::Coupons.hold!(coupon: coupon, user: @user, number: "HiddenOrder", lines: [ { item: "P1", cents: 20_000 } ])
    get admins_benefits_path("coupon", app_id: app.id)
    assert_select "tbody tr", count: 1
    assert_select "tbody .point-origin.d-inline-block.mw-100[data-bs-placement=top][title*=?]", app.appid
    get admins_benefit_path("coupon", coupon)
    assert_select "dd .point-origin.d-inline-block.mw-100[data-bs-placement=top][title*=?]", @origin_app.appid
    assert_equal 2, Coupon.where(user: @user).count
    assert_raises(Marketing::Error) { issue(row, "third") }
    Admins::UserAccess.policy = ->(_) { { app_ids: [ app.id ], user_ids: :all, fields: [] } }
    get admins_benefits_path("coupon", app_id: @origin_app.id)
    assert_response :not_found
    get admins_benefits_path("coupon", q: "HiddenOrder")
    assert_select "tbody tr", count: 0
    get admins_benefit_path("coupon", coupon)
    assert_response :ok
    refute_includes response.body, "HiddenOrder"
    refute_includes response.body, "Direct"
  end

  test "old issue form cannot send new conditions and expired vouchers are excluded from available" do
    row = offer("coupon")
    original = issue(row)
    input = coupon_fields.merge(discount: "10").deep_stringify_keys
    Marketing::Configuration.save!(row, input, actor: @actor)
    post issue_admins_offer_path("coupon", row), params: { issue: { number: "A2", user_no: @user.user_no, version: 0, reason: "核验" } }
    assert_response :see_other
    assert_equal 2000, Coupon.sole.snapshot["discount"]
    travel 12.days do
      get admins_benefits_path("coupon", state: "available")
      assert_select "tbody tr", count: 0
      get admins_benefits_path("coupon", state: "expired")
      assert_select "tbody tr", count: 1
      assert_equal "expired", original.status
    end
  end

  test "pass number without mobile access searches only the exact visible purchase and survives return" do
    plan = offer("plan")
    number = BusinessNumber.generate
    sale = Marketing::Passes.reserve!(offer: plan, user: @user, number: number, app: @origin_app, version: plan.lock_version)
    @other.update!(nickname: "旁人#{number}")
    another = reserve(plan, "other", user: @other)
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: :all, fields: [] } }
    filters = { app_id: @origin_app.id, state: "reserved", offer_id: plan.id, q: number, page: 1 }
    get admins_benefits_path("plan", filters)
    assert_response :ok
    assert_select "input[name=q][value=?]", number
    assert_select "tbody tr", count: 1, text: /#{number}/
    link = css_select("tbody a").sole["href"]
    assert_equal admins_benefit_path("plan", sale, filters), link
    get link
    assert_select "a[href=?]", admins_benefits_path("plan", filters), text: "返回列表"
    get css_select("a").find { |a| a.text.include?("返回列表") }["href"]
    assert_select "tbody tr", count: 1, text: /#{number}/

    get admins_benefit_path("plan", another, q: number)
    assert_select "a[href=?]", admins_benefits_path("plan", q: "••••"), text: "返回列表"

    other = App.create!(provider: "wechat", appid: "alternate", nickname: "分店", status: "active")
    UserApp.create!(user: @user, app: other, openid: "different")
    [ { app_id: other.id }, { state: "paid" }, { offer_id: plan.id + 1 }, { owner: @user.id } ].each do |change|
      get admins_benefits_path("plan", filters.merge(change))
      assert_select "tbody tr", count: 0
      refute_includes response.body, number
    end
    Admins::UserAccess.policy = ->(_) { { app_ids: [ other.id ], user_ids: :all, fields: [] } }
    get link
    assert_response :not_found
    get admins_benefit_path("plan", sale, q: number)
    assert_response :ok
    refute_includes response.body, number
    get admins_benefits_path("plan", q: number)
    assert_select "tbody tr", count: 0
    refute_includes response.body, number
  end

  test "pass search does not match masked nicknames or reveal long inputs from old links" do
    phone = "13000000123"
    number = "261226458219"
    @user.update!(mobile: phone, mobile_verified_at: Time.current, nickname: "••••")
    sale = buy(offer("plan"), number).pass_purchase
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: :all, fields: [ :mobile ] } }
    get admins_benefits_path("plan", q: phone)
    link = css_select("tbody a").sole["href"]
    assert_includes link, phone
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: :all, fields: [] } }
    get link
    refute_includes response.body, phone
    [ phone, "+86 130-0000-0123", "130.0000.0123", number.first(11), "#{number}0", "261226458218",
      "261226-458219", "••••" ].each do |q|
      get admins_benefits_path("plan", q: q)
      assert_response :ok
      assert_select "input[name=q][value=?]", "••••"
      assert_select "tbody tr", count: 0
      refute_includes response.body, q unless q == "••••"
    end
    get admins_benefits_path("plan", q: @user.user_no)
    assert_select "tbody tr", count: 1, text: /#{number}/
    get admins_benefit_path("plan", sale, q: "261226458218")
    refute_includes response.body, "261226458218"
    get admins_benefits_path("coupon", q: number)
    refute_includes response.body, number
  end

  test "pass search rechecks the original buyer and current holder on old links" do
    number = BusinessNumber.generate
    card = buy(offer("plan"), number)
    token = Marketing::Passes.gift!(card: card, user: @user, number: "transfer", deadline: 1.hour.from_now)
    Marketing::Passes.receive!(token: token, user: @other)
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: :all, fields: [] } }
    filters = { q: number, owner: @other.id, back: { q: number, page: 2 }, origin: { from: "offers", q: number, page: 3 } }
    get admins_benefits_path("plan", filters)
    assert_select "tbody tr", count: 1, text: /#{number}/
    link = css_select("tbody a").sole["href"]
    assert_includes link, "q=#{number}"
    assert_select "input[name='back[q]'], input[name='origin[q]']", count: 0
    assert_select "a[href=?]", admins_user_path(@other, page: 2)
    assert_select "a[href=?]", admins_offers_path("plan", page: 3)
    get admins_benefits_path("plan", q: number, owner: @user.id)
    assert_select "tbody tr", count: 0
    refute_includes response.body, number
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: [ @other.id ], fields: [] } }
    get link
    assert_response :ok
    refute_includes response.body, number
    get admins_benefits_path("plan", q: number, owner: @other.id)
    assert_select "tbody tr", count: 0
    refute_includes response.body, number
  end

  test "transferred purchase is listed for its holder and masks the original customer outside scope" do
    card = buy(offer("plan"))
    token = Marketing::Passes.gift!(card: card, user: @user, number: "gift", deadline: 1.hour.from_now)
    Marketing::Passes.receive!(token: token, user: @other)
    args = { number: "ext", deadline: 70.days.from_now.to_date.iso8601, reason: "核实延期" }
    patch adjust_admins_benefit_path("plan", card.pass_purchase), params: { adjustment: args.merge(holder: @user.id) }
    assert_response :forbidden
    assert_empty MarketingEvent.where(action: "extend")
    patch adjust_admins_benefit_path("plan", card.pass_purchase), params: { adjustment: args.merge(holder: @other.id) }
    assert_response :see_other
    assert_equal 1, Log.where(action: "plan.extend", target_id: @other.id).count
    get admins_benefits_path("plan")
    assert_select "tbody td[data-label=购买人编号]", text: @user.user_no
    assert_select "tbody td[data-label=持有人编号]", text: @other.user_no
    get admins_benefits_path("plan", owner: @user.id)
    assert_select "tbody tr", count: 0
    get admins_benefits_path("plan", owner: @other.id)
    assert_select "thead th > span.d-inline-flex.align-items-center.gap-1 > button[aria-label=查看截止时间说明][data-bs-toggle=tooltip]", count: 1
    assert_select "tbody tr", count: 1
    get css_select("tbody a").sole["href"]
    assert_includes response.body, "小海"
    assert_includes response.body, "小琳"
    assert_select "form[action*=adjust] > .card-header h2.card-title", text: "套餐延期"
    Admins::UserAccess.policy = ->(_) { { app_ids: :all, user_ids: [ @other.id ], fields: [] } }
    get admins_benefits_path("plan", owner: @other.id)
    assert_select "tbody td[data-label=购买人编号]", text: "—"
    assert_select "tbody td[data-label=持有人编号]", count: 0
    refute_includes response.body, @user.user_no
    get admins_benefit_path("plan", card.pass_purchase)
    refute_includes response.body, @user.user_no
    assert_includes response.body, "授权范围外"
    refute_includes response.body, "小琳"
    assert_select "#events tbody tr td[data-label=业务编号]", text: "gift", count: 0
    assert_select "#events tbody tr td[data-label=业务编号]", text: "—", minimum: 1
    assert_select "form[action*=adjust]", count: 0
    patch adjust_admins_benefit_path("plan", card.pass_purchase), params: { adjustment: { number: "E", deadline: Date.tomorrow.iso8601, reason: "延长" } }
    assert_response :forbidden
  end
end

class MarketingBenefitOrderLinkTest < ActionDispatch::IntegrationTest
  include AppointmentService

  test "coupon detail links only the in-scope order that used this coupon" do
    coupon = voucher(29800)
    args = { key: "linked", values: @values.merge(at: @at, service_version: @service.lock_version, requested_taker_id: @taker.id) }
    choice = { choice: "coupon", coupon_id: coupon.id, use_points: false }
    ticket = @intake.preview(**args, **choice).ticket
    row = @intake.record!(**args, ticket: ticket)
    @pay.cover!(row.id, ticket: ticket)

    sign_in @desk
    get admins_benefit_path("coupon", coupon)
    assert_response :success
    assert_select "#pass-payment a[href=?]", admins_order_path(row), text: row.order_no
    assert_select "#events a[href=?]", admins_order_path(row), text: row.order_no, minimum: 1

    other = voucher
    other.update!(state: "used", order_number: row.order_no)
    get admins_benefit_path("coupon", other)
    assert_select "#pass-payment dd", text: row.order_no
    assert_select "a[href=?]", admins_order_path(row), count: 0
  end
end
