require "test_helper"

class PeizhenMembershipsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = create_authorized_admin!(username: "manager", role: "super_admin")
    @reader = create_authorized_admin!(username: "reader", role: "customer_service")
    @user = User.create!(platform: "wechat", nickname: "小林")
    @source_app = App.create!(appid: "member-shop", provider: "wechat", status: "active", appsecret: SecureRandom.hex)
    @identity = UserApp.create!(app: @source_app, user: @user, openid: "owner")
    sign_in @admin
  end

  test "ordinary at registration, count belongs to booking account while card payment belongs to buyer" do
    assert_equal PeizhenMemberships, Memberships.policy
    assert_equal "普通会员", account.level["name"]
    assert_empty MembershipEvent.all
    publish
    booking = User.create!(platform: "wechat")
    UserApp.create!(app: @source_app, user: booking, openid: "booking")
    { "service" => { completed: false }, "card" => { issued: false }, "redemption" => { redeemed: false },
      "overtime" => {}, "membership" => {}, "gift" => {} }.each do |kind, attributes|
      assert_nil complete("ignore", kind, 1000, **attributes)
    end
    assert_nil complete("free", "service", 0)
    assert_empty MembershipRecord.all
    2.times { complete("card", "card", 200_000, issued: true) }
    assert_equal({ "amount" => 200_000, "count" => 0 }, account.progress)
    assert_equal "basic", account.current["source"]
    2.times { complete("visit", "redemption", 0, redeemed: true, buyer: booking) }
    visits = Memberships::Account.read(booking)
    assert_equal({ "amount" => 0, "count" => 1 }, visits.progress)
    assert_equal "silver", visits.current["level"]
    assert_raises(ActiveRecord::RecordNotFound) { request_refund("visit", 0) }
    PeizhenMemberships.request_refund!(buyer: booking, number: "V", original: "visit", cents: 0)
    assert_raises(Memberships::Denied) { PeizhenMemberships.resolve_refund!(buyer: booking, number: "V", outcome: "success", cents: 0) }
    sign_in @reader
    get admins_user_membership_path(booking)
    assert_response :success
    assert_select "button[aria-label=查看赠送等级说明]", count: 0
    assert_select "button[aria-label=查看本单复核说明]"
    token = css_select("input[name='review[token]']").sole["value"]
    assert_select "[data-review-reason][hidden] input[disabled]"
    assert_no_difference("Log.where(action: 'membership.review').count") do
      post review_admins_user_membership_path(booking), params: { review: { number: "V", token: token, choice: "keep" } }
      assert_response :unprocessable_content
    end
    post review_admins_user_membership_path(booking), params: { review: { number: "V", token: token, choice: "recommended" } }
    assert_response :see_other
    assert_equal 1, visits.progress["count"]
    audit = Log.find_by!(action: "membership.review")
    get admins_root_path
    assert_select "a[href=?]", admins_operation_log_path(audit), count: 0
    get admins_operation_log_path(audit)
    assert_response :success
    get admins_user_membership_path(booking)
    assert_response :success
    2.times { PeizhenMemberships.resolve_refund!(buyer: booking, number: "V", outcome: "success", cents: 0) }
    assert_equal 0, visits.progress["count"]
    assert_equal "basic", visits.current["source"]
    assert_equal 200_000, account.progress["amount"]
  end

  test "only the chosen thresholds matter, no automatic downgrade, projected card refunds and actual results" do
    levels = publish.levels
    submit = ->(basis, items) do
      Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version, levels: items,
        basis: basis, mode: "difference", reason: "切换依据")
    end
    reversed = levels.map { |l| l.merge("amount" => 1000 - l["rank"]) }
    submit.call("count", reversed)
    assert_raises(Memberships::Error) { submit.call("amount", reversed) }
    assert_equal "count", account.rules.basis
    complete("C", "card", 200_000, issued: true)
    submit.call("amount", levels)
    assert_equal "diamond", account.current["level"]
    request_refund("C", 100_000)
    request_refund("C", 100_000, "progress", "R2")
    assert_equal "basic", account.records.find_by!(number: "R2").data.dig("proposal", "target")
    assert_equal 200_000, account.progress["amount"]
    resolve(99_999)
    resolve(100_000, "R2")
    assert_equal 1, account.progress["amount"]
    assert_equal "diamond", account.current["level"]
    assert account.records.find_by!(number: "R2").data["follow_up"]
    get admins_user_membership_path(@user)
    assert_select "input[name='review[token]']", count: 1
    assert_select "dd", text: "调整为普通会员"
  end

  test "verified member discounts only, former qualification, partial and full refunds" do
    levels = publish.levels.map { |item| item.merge("auto" => false, "minimum" => 20_000, "discount" => 2000,
      "overrides" => { "P2" => "off", "P3" => { "minimum" => 10_000, "discount" => 3000 } }) }
    Memberships::Rules.publish!(actor: @admin, version: 1, levels: levels, basis: "count", mode: "difference", reason: "项目优惠")
    snapshot = ->(service) { PeizhenMemberships.benefit(buyer: @user, service: service, kind: "service", subtotal: 30_000) }
    original = snapshot.call("P1")
    buy("gold", 9900)
    assert_equal 0, original["discount"]
    assert_nil PeizhenMemberships.benefit(buyer: @user, service: "P1", kind: "overtime", subtotal: 30_000)
    complete("old", "service", 30_000, snapshot: original)
    %w[P1 P2 P3].each { |id| complete(id, "service", 20_000, snapshot: snapshot.call(id)) }
    complete("full", "service", 20_000, snapshot: snapshot.call("P1").merge("discount" => 1000))
    request_refund("full", 20_000)
    resolve(20_000)
    assert_equal 5000, account.evidence["discount"]
    assert_equal %w[P1 P3], account.evidence["confirmed"].sort
    request_refund("P1", 10_000, "progress", "R2")
    assert_equal [ "P1" ], account.evidence["pending"]
    resolve(9500, "R2")
    assert_equal [ [ "P1", 2000, 9500 ] ], account.evidence["partial"]
    assert_equal 3000, account.evidence["discount"]
    assert_equal "gold", account.current["purchase"]
  end

  test "revocation, scoped operator, old links and member log visibility" do
    publish
    operator = create_authorized_admin!(username: "owner", role: "operator")
    sign_in operator
    get admins_membership_settings_path
    assert_response :ok
    assert_select "#sidebar-menu a[aria-current=page]", text: "营销设置"
    assert_select "nav[aria-label=营销设置] a[aria-current=page][href=?]", admins_membership_settings_path
    grant = Setting.find_by!(key: "admin_user_access:#{operator.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @user.id ]))
    get admins_membership_settings_path
    assert_response :forbidden
    get admins_user_membership_path(User.create!(platform: "wechat"))
    assert_response :not_found
    attrs = { level: "gold", reason: "回访", key: "G", revision: account.revision }
    sign_in @reader
    post gift_admins_user_membership_path(@user), params: { gift: attrs }
    assert_response :forbidden
    patch admins_membership_settings_path, params: { membership: { version: 1 } }
    assert_response :forbidden
    sign_in operator
    get admins_user_membership_path(@user)
    assert_select "button[aria-label=查看赠送等级说明]"
    post gift_admins_user_membership_path(@user), params: { gift: attrs }
    assert_response :see_other
    get admins_user_membership_path(@user)
    assert_select "td[data-label=经办人]", text: "##{operator.id}"
    assert_select "td[data-label=操作原因]", text: "回访"
    log = Log.find_by!(action: "membership.gift")
    get admins_operation_log_path(log)
    assert_response :success
    grant.destroy!
    post gift_admins_user_membership_path(@user), params: { gift: attrs.merge(key: "K", level: "diamond", revision: account.revision) }
    assert_response :not_found
    assert_raises(Memberships::Denied) { Memberships::Account.write(@user, actor: operator, action: :gift) { flunk } }
    get admins_operation_log_path(log)
    assert_response :not_found
    assert_equal "gold", account.current["level"]
    assert_equal 1, Log.where(action: "membership.gift").count
  end

  test "new acquisition defeats older decision; old paid basis does not finance another upgrade" do
    publish
    buy("silver", 3900)
    2.times { |i| complete("S#{i}", "service", 300) }
    assert_equal "auto", account.current["source"]
    assert_equal 19_900, account.quote("diamond")["due"]
    request_refund("S0", 300)
    Memberships::Account.write(@user, actor: @reader, action: :review) do |a|
      a.review!(number: "R", expected: a.suggestion(a.records.find_by!(number: "R")), choice: "recommended", reason: nil)
    end
    complete("S2", "service", 300)
    resolve(300)
    assert_equal "diamond", account.current["level"]
    assert_nil account.current["purchase"]
    assert account.records.find_by!(number: "R").data["follow_up"]
    assert_equal 2, account.progress["count"]
    old = Memberships.policy
    begin
      Memberships.policy = nil
      get admins_user_membership_path(@user)
      assert_response :not_found
      assert @user.business_history?
      assert_raises(Memberships::Denied) { complete("S3", "service", 300) }
    ensure
      Memberships.policy = old
    end
    assert_equal "diamond", account.current["level"]
  end

  def complete(number, kind, cents, buyer: @user, completed: true, **options)
    PeizhenMemberships.completed!(buyer: buyer, app: @source_app, number: number, kind: kind,
      paid_cents: cents, completed: completed, **options)
  end

  test "membership history separates level changes, references and permitted reasons" do
    get admins_user_membership_path(@user)
    assert_select "table.membership-events", count: 0
    assert_includes response.body, "暂无变动记录"
    publish
    write { |a| a.complete!(number: "S123", kind: "service", cents: 5000) }
    request_refund("S123", 5000)
    gift = { level: "gold", reason: "老客户回访", key: "private-gift-key", revision: account.revision }
    post gift_admins_user_membership_path(@user), params: { gift: gift }
    assert_response :see_other
    get admins_user_membership_path(@user)
    assert_select ".membership-events tbody tr", count: 3
    assert_select "td[data-label=等级变化]", text: /普通会员 → 银卡/
    assert_select "td[data-label=等级变化]", text: "仍为银卡"
    assert_select "td[data-label=等级变化]", text: /银卡 → 金卡/
    assert_select "td[data-label=关联单号]", text: "S123"
    assert_select "td[data-label=关联单号]", text: "R"
    assert_select "td[data-label=关联单号] [data-list-text]", count: 0
    assert_select "td[data-label=经办人]", text: "##{@admin.id}"
    assert_select "td[data-label=操作原因]", text: "老客户回访"
    assert_not_includes response.body, "private-gift-key"
    sign_in @reader
    get admins_user_membership_path(@user)
    assert_response :ok
    assert_select ".membership-events tbody tr", count: 3
    assert_select "td[data-label=经办人]", count: 0
    assert_not_includes response.body, "老客户回访"
  end

  test "price, version, identity and purchase confirmation are server bound" do
    publish
    headers = headers_for(@identity)
    path = api_mini_program_membership_path(@source_app.appid)
    get quote_api_mini_program_membership_path(@source_app.appid, target: "silver"), headers: headers
    assert_response :success
    token = response.parsed_body["confirmation"]
    stranger = UserApp.create!(app: @source_app, user: User.create!(platform: "wechat"), openid: "stranger")
    post path, params: { confirmation: token }, headers: headers_for(stranger)
    assert_response :conflict
    post path, params: { confirmation: token, cents: 0 }, headers: headers
    assert_response :bad_request
    2.times do
      post path, params: { confirmation: token }, headers: headers
      assert_response :success
      assert_equal 3900, response.parsed_body["due"]
    end
    number = MembershipRecord.sole.number
    write { |a| a.prepare!(number: number) }
    publish
    2.times { write { |a| a.settle!(number: number, outcome: "paid", cents: 3900) } }
    assert_equal "reconcile", MembershipRecord.sole.state
    assert_equal "basic", account.current["source"]
  end

  test "successive credit, retain then cancel, full price dependencies and free confirmation" do
    publish
    buy("silver", 3900)
    buy("gold", 6000)
    assert_equal 10_000, account.quote("diamond")["due"]
    assert_raises(Memberships::Conflict) { request_refund("silver", 3900, "end") }
    request_refund("gold", 5900, "retain")
    review
    resolve(5900)
    assert_equal 4000, account.quote("diamond")["credit"]
    assert_raises(Memberships::Conflict) { request_refund("silver", 3900, "end", "R2") }
    request_refund("gold", 100, "end", "R2")
    review("R2")
    resolve(100, "R2")
    assert_equal "silver", account.current["purchase"]
    publish(mode: "full")
    buy("gold", 9900, "full")
    assert_raises(Memberships::Conflict) { request_refund("silver", 3900, "end", "R3") }
    publish(price: 9000)
    buy("diamond", 0)
    assert_equal "diamond", account.current["level"]
    request_refund("diamond", 0, "end", "R4")
    review("R4")
    resolve(0, "R4")
    assert_equal "full", account.current["purchase"]
    assert_equal 0, account.progress["amount"]
  end

  test "gift survives failed refund, old qualification and audit failure" do
    publish
    buy("silver", 3900)
    request_refund("silver", 200, "end")
    review
    write { |a| a.resolve_refund!(number: "R", outcome: "failed", cents: 0) }
    assert_equal "silver", account.current["purchase"]
    request_refund("silver", 200, "end", "R2")
    review("R2")
    attrs = { level: "gold", key: "G1", reason: "体验", revision: account.revision }
    fail_log = ->(row) { raise ActiveRecord::RecordNotSaved if row.category == "membership" }
    Log.set_callback(:create, :before, fail_log)
    begin
      post gift_admins_user_membership_path(@user), params: { gift: attrs }
      assert_response :unprocessable_content
      assert_equal "silver", account.current["purchase"]
    ensure
      Log.skip_callback(:create, :before, fail_log)
    end
    2.times { post gift_admins_user_membership_path(@user), params: { gift: attrs } }
    resolve(200, "R2")
    assert_equal "gift", account.current["source"]
    assert_equal 0, account.quote("diamond")["credit"]
    assert_equal 1, Log.where(action: "membership.gift").count
  end

  test "settings form validates active thresholds, stores version, shows history and rejects stale posts" do
    get admins_membership_settings_path
    assert_select "form.settings-sheet[data-unsaved=false] .settings-row", count: 2
    assert_select "#membership_basis_count[checked] + label", text: "累计有效次数"
    assert_select "#membership_mode_difference[checked] + label", text: "补差价"
    assert_select "[data-basis-impact][data-current-basis=count][hidden]"
    assert_select ".card-footer button[type=submit]", text: "保存设置"
    assert_select "input[name*=levels]", count: 0
    get admins_membership_levels_path
    assert_response :ok
    assert_select "a[href=?]", new_admins_membership_level_path
    get new_admins_membership_level_path
    assert_response :ok
    category = Category.create!(name: "门诊", kind: "service")
    %w[A B C D].each do |code|
      Service.create!(name: "门诊#{code}", code: code, category: category, duration: 60, enabled: true, price: 3000,
        rules: { "requires_presence" => true, "no_skill_required" => true })
    end
    selected = { chosen: %w[A B], exceptions: { A: { mode: "inherit" }, B: { mode: "off" },
      C: { mode: "custom", minimum: "15", discount: "2" }, D: { mode: "inherit" } } }
    fields = { version: "0", reason: "设置权益", rank: "1", name: "星级", enabled: "1", auto: "1",
      count: "1", minimum: "20", discount: "1.25", coverage: "selected" }
    post admins_membership_levels_path, params: { **selected, level: fields }
    assert_redirected_to admins_membership_levels_path
    follow_redirect!
    assert_select "tbody td", text: "#1"
    rules = Memberships::Rules.current
    assert_equal 1, rules.version
    code = rules.levels.sole["code"]
    assert_equal [ 125, 0, 200, 0 ], %w[A B C D].map { |s| rules.benefit(code, s, 3000) }
    post admins_membership_levels_path, params: { **selected, level: fields }
    assert_response :see_other
    assert_equal 1, Memberships::Rules.current.version
    settings = { basis: "amount", mode: "full", version: "1", reason: "切换消费" }
    patch admins_membership_settings_path, params: { membership: settings }
    assert_response :unprocessable_content
    assert_select "form.settings-sheet[data-unsaved=true]" do
      assert_select "#membership_basis_amount[checked] + label", text: "累计消费金额"
      assert_select "#membership_mode_full[checked] + label", text: "全额购买"
      assert_select "[data-basis-impact][data-current-basis=count]"
    end
    assert_equal 1, Memberships::Rules.current.version
    get edit_admins_membership_level_path(1, q: "星级", status: "enabled")
    assert_response :ok
    assert_select "input[value='星级']"
    assert_select "input[type=radio][name='level[auto]'][value='1'][checked]"
    assert_select "button[data-bs-toggle=tooltip][aria-label=查看允许自动升级说明]"
    assert_operator response.body.index('id="level_auto"'), :<, response.body.index('id="level_coverage"')
    assert_operator response.body.index('id="level_auto"'), :<, response.body.index('id="level_description"')
    fields = fields.except(:enabled).merge(version: "1", discount: "21", amount: "120")
    patch admins_membership_level_path(1), params: { **selected, level: fields }
    assert_response :unprocessable_content
    assert_select "input.is-invalid[aria-describedby=level-error]"
    assert_select "#level-error", text: "减免金额不能超过优惠门槛"
    assert_equal 1, Memberships::Rules.current.version
    get admins_operation_log_path(Log.where(action: "membership.configure").sole)
    assert_response :ok
    assert_includes response.body, "星级"
    assert_select "a[href=?]", admins_membership_levels_path
    patch admins_membership_level_path(1, q: "星", status: "enabled"), params: { **selected, level: fields.merge(discount: "2") }
    assert_redirected_to admins_membership_levels_path(q: "星", status: "enabled")
    assert_equal code, Memberships::Rules.current.levels.sole["code"]
    patch admins_membership_settings_path, params: { membership: settings.merge(version: "2") }
    assert_redirected_to admins_membership_settings_path
    assert_equal "amount", Memberships::Rules.current.basis
    assert_equal 200, Memberships::Rules.current.levels.sole["discount"]
    patch admins_membership_settings_path, params: { membership: settings.merge(version: "3", levels: { fake: { name: "无效" } }) }
    assert_redirected_to admins_membership_levels_path
    assert_equal 3, Memberships::Rules.current.version
  end

  test "level forms share segmented controls, preserve the plan on edits and apply the new status with a version check" do
    publish
    [ new_admins_membership_level_path, edit_admins_membership_level_path(1) ].each do |path|
      get path
      assert_response :ok
      assert_select ".card-header [role=radiogroup], [role=switch], input[name='level[plan]']", count: 0
      assert_select ".card-body #level_enabled_1[checked]"
      assert_select ".card-header:has(h2:contains('升级规则')) + .card-body" do
        assert_select "#level_auto[role=radiogroup] input[type=radio]", count: 2
        assert_select "#level_paid[role=radiogroup] input[type=radio]", count: 2
        assert_select "#level_price"
      end
    end
    assert_select "#level_paid_1[checked]"
    assert_select "#level_price[value='39']"
    assert_select "form[data-disable-field='level[enabled]'][data-disable-value='0']"
    assert_select ".modal h2", text: "停用会员等级"
    buy("silver", 3900)
    fields = { version: "1", rank: "1", name: "银卡", enabled: "0", auto: "1", count: "1", coverage: "all",
      paid: "1", price: "49", plan: "untrusted" }
    url = admins_membership_level_path(1, q: "银")
    patch url, params: { level: fields, exceptions: {} }
    assert_redirected_to admins_membership_levels_path(q: "银")
    silver = account.rules.level("silver")
    assert_not silver["enabled"]
    assert_equal [ "plan-silver", 4900 ], silver.values_at("plan", "price")
    assert_equal "silver", account.current["level"]
    order = MembershipRecord.find_by!(kind: "purchase", number: "silver")
    assert_equal [ "plan-silver", 3900 ], order.data.values_at("plan", "price")
    patch url, params: { level: fields.merge(enabled: "1"), exceptions: {} }
    assert_not account.rules.level("silver")["enabled"]
    get edit_admins_membership_level_path(1)
    assert_select "#level_enabled_0[checked]"
    assert_select ".modal h2", text: "启用会员等级"
    patch url, params: { level: fields.merge(version: "2", enabled: "1"), exceptions: {} }
    assert account.rules.level("silver")["enabled"]
    sign_in @reader
    patch url, params: { level: fields.merge(version: "3"), exceptions: {} }
    assert_response :forbidden
    assert_equal 3, account.rules.version
  end

  test "disabled upgrade drafts survive unrelated errors but do not grant eligibility" do
    fields = { version: "0", name: "银卡", rank: "1", enabled: "1", coverage: "all", paid: "1",
      price: "19.99", auto: "0", retained_count: "5", retained_amount: "20.40" }
    post admins_membership_levels_path, params: { level: fields.merge(rank: ""), exceptions: {} }
    assert_response :unprocessable_content
    assert_select "#level_count[value='5']"
    assert_select "#level_amount[value='20.4']"
    post admins_membership_levels_path, params: { level: fields, exceptions: {} }
    assert_response :see_other
    assert_empty account.rules.automatic
    get edit_admins_membership_level_path(1)
    assert_select "#level_count[value='5']"
    assert_select "#level_amount[value='20.4']"
    patch admins_membership_level_path(1), params: { level: fields.except(:price).merge(version: "1", auto: "1",
      count: "5", paid: "0", retained_price: "29.99"), exceptions: {} }
    assert_response :see_other
    assert_equal [ nil, nil, 2999 ], account.rules.levels.sole.values_at("price", "plan", "inactive_price")
    assert_raises(Memberships::Conflict) { account.quote(account.rules.levels.sole.fetch("code")) }
  end

  test "paid upgrades use a server plan, require a valid price and ignore inactive prices" do
    fields = { version: "0", rank: "1", name: "优享", enabled: "1", auto: "0", coverage: "all", paid: "1" }
    [ "", "0", "1.001" ].each do |price|
      post admins_membership_levels_path, params: { level: fields.merge(price: price), exceptions: {} }
      assert_response :unprocessable_content
      assert_select "#level_price.is-invalid"
      assert_select "#level_paid_1[checked]"
      assert_select "#level_auto_0[checked]"
      assert_equal 0, account.rules.version
    end
    post admins_membership_levels_path, params: { level: fields.merge(price: "19.90"), exceptions: {} }
    assert_redirected_to admins_membership_levels_path
    first = account.rules.levels.sole
    assert first["plan"].present?
    assert_equal 1990, account.quote(first["code"])["due"]
    url = admins_membership_level_path(1)
    fields.merge!(version: "1", paid: "0", price: "19.90")
    patch url, params: { level: fields, exceptions: {} }
    assert_response :unprocessable_content
    assert_equal 1, account.rules.version
    patch url, params: { level: fields.merge(auto: "1", count: "1"), exceptions: {} }
    assert_redirected_to admins_membership_levels_path
    assert_equal [ nil, nil ], account.rules.levels.sole.values_at("plan", "price")
    assert_raises(Memberships::Conflict) { account.quote(first["code"]) }
    get edit_admins_membership_level_path(first["list_id"])
    assert_select "#level_price[value='19.9']"
    assert_select "#level_paid_0[checked]"
    patch url, params: { level: fields.merge(version: "2", paid: "1", price: "25"), exceptions: {} }
    assert_equal [ first["plan"], 2500 ], account.rules.levels.sole.values_at("plan", "price")
  end

  test "separate status confirmation preserves existing qualifications and respects current version and rights" do
    publish
    write { |a| a.complete!(number: "VISIT", kind: "service", cents: 1500) }
    assert_equal "silver", account.current["level"]
    status = status_admins_membership_level_path(1)
    input = { enabled: "0", version: "1" }
    patch status, params: { level: input.merge(version: "0") }
    assert_equal 1, Memberships::Rules.current.version
    patch status, params: { level: input }
    assert_redirected_to admins_membership_levels_path
    assert_not account.rules.level("silver")["enabled"]
    assert_equal "silver", account.current["level"]
    get admins_membership_levels_path(status: "disabled", q: "银")
    assert_select "tbody tr", count: 1
    assert_select "a", text: "重置筛选"
    patch status, params: { level: input.merge(enabled: "1") }
    assert_not account.rules.level("silver")["enabled"]
    patch status, params: { level: input.merge(enabled: "1", version: "2") }
    assert account.rules.level("silver")["enabled"]
    assert_equal 3, account.rules.version
    get edit_admins_membership_level_path(999)
    assert_response :not_found
    sign_in @reader
    get admins_membership_levels_path
    assert_response :forbidden
    get new_admins_membership_level_path
    assert_response :forbidden
    patch status, params: { level: input.merge(version: "3") }
    assert_response :forbidden
    assert_equal 3, account.rules.version
  end

  test "readers cannot bypass disabled policy or use the writer after a transaction" do
    old = write { |book| book }
    [ old, account ].each do |reader|
      assert_raises(Memberships::Denied) { reader.complete!(number: "B", kind: "service", cents: 10) }
    end
    assert_empty MembershipRecord.all
  end

  test "no downgrade suggestion for a partial refund after a threshold increase" do
    rules = publish
    write { |a| a.complete!(number: "A", kind: "service", cents: 30000) }
    levels = rules.levels.map { |item| item.merge("count" => item["count"] * 2) }
    Memberships::Rules.publish!(actor: @admin, version: 1, levels: levels, basis: "count", mode: "full", reason: "提高门槛")
    request_refund("A", 29900)
    assert_not account.suggestion(account.records.find_by!(number: "R"))["review"]
    resolve(29900)
    assert_equal 1, account.progress["count"]
    assert_equal "silver", account.current["level"]
    request_refund("A", 100, "progress", "R2")
    resolve(100, "R2")
    assert account.records.find_by!(number: "R2").data["follow_up"]
    assert_equal "silver", account.current["level"]
  end

  test "pending reviews keep independent request numbers and decisions" do
    publish
    3.times do |i|
      write { |a| a.complete!(number: "VISIT-#{i}", kind: "service", cents: 1500) }
      request_refund("VISIT-#{i}", 500, "progress", "REVIEW-#{i}")
    end
    get admins_user_membership_path(@user)
    assert_select "h2", text: "待复核 · 3 笔"
    assert_select "button[data-bs-target^='#review-']", count: 3
    assert_select ".modal form:has(select[data-review-choice])", count: 3 do
      assert_select "input[name='review[number]']", count: 3
    end
    assert_select "details:not([open]) table[aria-label='关联交易']", count: 1
    numbers = css_select("input[name='review[number]']").map { |input| input["value"] }
    assert_equal %w[REVIEW-0 REVIEW-1 REVIEW-2], numbers
    assert_select ".modal-dialog-scrollable select[data-review-choice][data-inline-dropdown]", count: 3
    tokens = css_select("input[name='review[token]']").map { |input| input["value"] }
    post review_admins_user_membership_path(@user), params: { review: { number: numbers.second, token: tokens.second, choice: "recommended" } }
    assert_redirected_to admins_user_membership_path(@user)
    follow_redirect!
    assert_select "h2", text: "待复核 · 2 笔"
    assert_equal %w[REVIEW-0 REVIEW-2], css_select("input[name='review[number]']").map { |input| input["value"] }
    assert_equal %w[pending approved pending], account.records.where(kind: "refund").order(:id).pluck(:state)
  end

  test "fee refund may be reduced but cannot exceed the approved amount" do
    publish
    buy("silver", 3900)
    request_refund("silver", 3900, "end")
    get admins_user_membership_path(@user)
    token = css_select("input[name='review[token]']").sole["value"]
    post review_admins_user_membership_path(@user), params: { review: { number: "R", token: token, choice: "approve",
      reason: "本人确认部分退会费", amount: "35.25" } }
    assert_response :see_other
    assert_raises(Memberships::Conflict) { resolve(3900) }
    resolve(3525)
    assert_equal "basic", account.current["level"]
    assert_equal 375, account.records.find_by!(number: "silver").net
  end

  test "lists keep amounts and numbers whole and the detail names services beside their codes" do
    category = Category.create!(name: "门诊", kind: "service")
    Service.create!(name: "门诊陪诊", code: "SV-VISIT", category: category, duration: 60, enabled: true, price: 3000,
      rules: { "requires_presence" => true, "no_skill_required" => true })
    publish
    levels = Memberships::Rules.current.levels.map do |level|
      level.merge("minimum" => 20_000, "discount" => 1500, "services" => %w[SV-VISIT SV-GONE], "overrides" => { "SV-VISIT" => "off" })
    end
    Memberships::Rules.publish!(actor: @admin, version: 1, basis: "count", mode: "difference", levels: levels, reason: "调整")
    Memberships::Account.write(@user, actor: @admin, action: :gift) do |a|
      a.gift!(code: "silver", reason: "回访", expected: a.revision, key: "names")
    end

    get admins_user_membership_path(@user)
    assert_select "dt", text: "适用项目"
    assert_select "dd span", text: "门诊陪诊（SV-VISIT）"
    assert_select "dd span", text: "SV-GONE"
    assert_select "dd span", text: "门诊陪诊（SV-VISIT） 不优惠"
    get admins_membership_roster_path
    assert_select "td[data-label=下一级门槛]", text: /金卡\s+2 次/
    assert_select "td[data-label=升级进度] [data-list-text]", count: 0
    get admins_membership_levels_path
    assert_select "td[data-label=默认优惠]", text: "满 200 元 减 15 元", count: 3
    assert_select "td[data-label=升级条件] [data-list-text], td[data-label=默认优惠] [data-list-text]", count: 0
  end

  test "a level without referenced services never reads the catalog" do
    offer_services([], {})
    unexpected = ->(*, **) { raise "catalog must not be read" }
    queries = with_replaced(Catalog, :options, unexpected) do
      service_queries { get admins_user_membership_path(@user) }
    end
    assert_response :success
    assert_select "dd", text: "全部项目"
    assert_select "dt", text: "项目例外", count: 0
    assert_empty queries
  end

  test "service names keep their punctuation and only referenced codes are read" do
    category = Category.create!(name: "门诊", kind: "service")
    %w[SV-DOT SV-OTHER SV-PAUSED].each do |code|
      Service.create!(name: "门诊 · 全程 · #{code}", code: code, category: category, duration: 60, enabled: true,
        price: 3000, rules: { "requires_presence" => true, "no_skill_required" => true })
    end
    Service.find_by!(code: "SV-PAUSED").update!(enabled: false)
    offer_services(%w[SV-DOT SV-GONE SV-PAUSED], { "SV-DOT" => "off" })

    queries = service_queries { get admins_user_membership_path(@user) }

    assert_response :success
    assert_select "dd span", text: "门诊 · 全程 · SV-DOT（SV-DOT）"
    assert_select "dd span", text: "门诊 · 全程 · SV-DOT（SV-DOT） 不优惠"
    assert_select "dd span", text: "SV-GONE"
    assert_select "dd span", text: "SV-PAUSED"
    refute_includes response.body, "门诊 · 全程 · SV-PAUSED"
    refute_includes response.body, "SV-OTHER"
    assert_operator queries.size, :<=, 2
    assert queries.all? { |sql| sql.match?(/"services"\."code" (IN|=)/) }, queries.join("\n")
  end

  test "without catalog permission only the stored codes are shown and no name is read" do
    category = Category.create!(name: "门诊", kind: "service")
    Service.create!(name: "门诊陪诊", code: "SV-VISIT", category: category, duration: 60, enabled: true, price: 3000,
      rules: { "requires_presence" => true, "no_skill_required" => true })
    offer_services(%w[SV-VISIT], { "SV-VISIT" => "off" })

    queries = with_replaced(Catalog, :access, ->(*, **) { [] }) do
      service_queries { get admins_user_membership_path(@user) }
    end

    assert_response :success
    assert_select "dd span", text: "SV-VISIT"
    assert_select "dd span", text: "SV-VISIT 不优惠"
    refute_includes response.body, "门诊陪诊"
    assert_empty queries
  end

  private

  def offer_services(services, overrides)
    publish
    levels = Memberships::Rules.current.levels.map do |level|
      level.merge("minimum" => 20_000, "discount" => 1500, "services" => services, "overrides" => overrides)
    end
    Memberships::Rules.publish!(actor: @admin, version: 1, basis: "count", mode: "difference", levels: levels, reason: "调整")
    Memberships::Account.write(@user, actor: @admin, action: :gift) do |a|
      a.gift!(code: "silver", reason: "回访", expected: a.revision, key: "services")
    end
  end

  def service_queries
    queries = []
    record = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "services"') }
    ActiveSupport::Notifications.subscribed(record, "sql.active_record") { yield }
    queries
  end

  def with_replaced(target, name, replacement)
    original = target.method(name)
    target.define_singleton_method(name, &replacement)
    begin
      yield
    ensure
      target.define_singleton_method(name, original)
    end
  end

  def account = Memberships::Account.read(@user)
  def write(&block) = Memberships::Account.write(@user, &block)
  def headers_for(binding) = { "Authorization" => "Bearer #{MiniProgramSession.issue!(binding)[:token]}" }

  def publish(mode: "difference", price: 19_900)
    levels = %w[silver gold diamond].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[银卡 金卡 钻石][i], "enabled" => true, "rank" => i + 1,
        "auto" => true, "count" => i + 1, "amount" => (i + 1) * 5000,
        "plan" => "plan-#{code}", "price" => [ 3900, 9900, price ][i] }
    end
    Memberships::Rules.publish!(actor: @admin, version: Memberships::Rules.current.version,
      basis: Memberships.policy.default_basis, mode: mode, levels: levels, reason: "调整")
  end

  def buy(code, expected, number = code)
    offer = account.quote(code)
    assert_equal expected, offer["due"]
    write { |a| a.confirm!(number: number, app: @source_app, offer: offer) }
    return if expected.zero?

    assert_equal expected, write { |a| a.prepare!(number: number) }
    2.times { write { |a| a.settle!(number: number, cents: expected, outcome: "paid") } }
  end

  def request_refund(original, cents, intent = "progress", number = "R")
    write { |a| a.request_refund!(number: number, original: original, cents: cents, intent: intent) }
  end

  def resolve(cents, number = "R")
    write { |a| a.resolve_refund!(number: number, outcome: "success", cents: cents) }
  end

  def review(number = "R")
    Memberships::Account.write(@user, actor: @admin, action: :review) do |a|
      a.review!(number: number, expected: a.suggestion(a.records.find_by!(number: number)), choice: "approve", reason: "同意")
    end
  end
end
