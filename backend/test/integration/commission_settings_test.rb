require "test_helper"
require_relative "../support/appointment_setup"

class CommissionSettingsTest < ActionDispatch::IntegrationTest
  include AppointmentSetup
  include Devise::Test::IntegrationHelpers

  setup do
    prepare_appointments
    @admin = create_authorized_admin!(username: "commission_admin")
    @operator = create_authorized_admin!(username: "commission_operator", role: "operator")
    @desk = create_authorized_admin!(username: "commission_desk", role: "customer_service")
    sign_in @operator
  end

  test "suggestions only take effect when saved and preserve other settings and explicit zeros" do
    assert_no_difference([ "Setting.count", "Log.count" ]) do
      draft = form
      assert_equal %w[80 100 3], draft.values_at(:rate, :overtime, :days)
      assert_equal [ "" ] * 5, draft.values_at(:cost, :reserve, :travel, :minutes, :hourly)
      assert_select "a[href=?]", admins_commission_settings_path, minimum: 1
      assert_includes response.body, "尚未设置"
      assert_select "form.settings-sheet.gap-3 > section.card > .card-header .card-title", count: 2
      assert_select "form.settings-sheet > section.card:first-of-type .settings-row input[required]", count: 3
      assert_select "form.settings-sheet > section.card:last-of-type .settings-row input:not([required])", count: 5
      assert_select "form.settings-sheet > div.card > .card-body [data-admin-submit]", count: 1
      submit(draft, forecast_preview: "1")
      assert_response :success
      assert_select "#commission-forecast.card > [data-forecast] tr", text: /陪同问诊.*150\.4/m
      assert_select "#commission-forecast [role=region][tabindex='0'] thead.sticky-top"
      assert_select "#commission-forecast .card-header", text: /共 [0-9]+ 项/
      assert_select "[data-forecast] .table-mobile-md td[data-label='应付佣金']", text: "150.4"
      assert_select "[data-forecast] .table-mobile-md td[data-label='扣成本后']", text: "—"
    end
    assert_nil policy
    other = Setting.create!(key: "operations", settings: { agreements: { signup: "kept" }, forecast: { unrelated: 42 } })
    draft = form.merge(days: "0", cost: "0", minutes: "0", hourly: "9.99")
    assert_difference("changes.count", 1) { submit(draft) }
    assert_redirected_to admins_commission_settings_path
    assert_equal({ "rate_bps" => 8000, "overtime_bps" => 10_000, "settle_days" => 0 }, policy)
    assert_equal({ "unrelated" => 42, "cost_cents" => 0, "hourly_cents" => 999, "travel_minutes" => 0 }, other.reload.settings["forecast"])
    assert_equal "kept", other.settings.dig("agreements", "signup")
    assert_not_includes changes.sole.details.to_json, "kept"
    assert_equal "未设置 → 0 元", OperationLogDetails.for(changes.sole).rows["每单直接成本"]
    assert_no_difference("changes.count") do
      current = form
      assert_equal [ "0", "0", "0", "9.99", "" ], current.values_at(:days, :cost, :minutes, :hourly, :reserve)
      submit(current)
      assert_response :see_other
    end
    submit(form.merge(cost: ""))
    assert_not other.reload.settings["forecast"].key?("cost_cents")
    assert_equal 42, other.settings.dig("forecast", "unrelated")
    assert_nil PeizhenForecast.new({ "commission" => policy, "operations" => other.settings }).estimate(@service).first[:remaining]
  end

  test "invalid preexisting rules are never replaced with defaults" do
    bad = Setting.create!(key: "commission", settings: { rate_bps: "unknown" })
    get admins_commission_settings_path
    assert_redirected_to admins_root_path
    get edit_admins_service_path(@service)
    assert_response :ok
    assert_select ".text-warning", text: /核实项目和平台/
    assert_select "#service_commission_revision", count: 0
    assert_equal "unknown", bad.reload.settings["rate_bps"]
    assert_empty changes
  end

  test "invalid or partial settings cannot erase previous values or publish a proposal" do
    prior = Setting.create!(key: "commission", settings: { rate_bps: 0, untouched: 17 })
    draft = form
    assert_equal "0", draft[:rate]
    assert_no_difference("changes.count") do
      [ { rate: "100.01" }, { overtime: "-0.01" }, { rate: "1.001" }, { rate: "" }, { days: "0.2" }, { days: "-1" },
        { cost: "1.004" }, { reserve: "-1" }, { travel: "x" }, { minutes: "1.5" }, { hourly: "-1" }, { revision: "other" } ].each do |case_values|
        submit(draft.merge(case_values))
        assert_response :unprocessable_content
      end
      submit(draft.except(:cost))
      assert_response :unprocessable_content
    end
    assert_equal({ "rate_bps" => 0, "untouched" => 17 }, prior.reload.settings)
    submit(draft.merge(rate: "80.02", overtime: "0"))
    assert_response :see_other
    assert_equal [ 8002, 0, 17 ], policy.values_at("rate_bps", "overtime_bps", "untouched")
  end

  test "insufficient positive margin requires a matching estimate and reason before publication" do
    @service.update!(price: 30_000, duration: 240, rules: @service.rules.merge("points" => { "redeem" => false }))
    input = form.merge(cost: "8", reserve: "60", travel: "20", minutes: "30", hourly: "50")
    submit(input)
    assert_response :unprocessable_content
    assert_select "[data-forecast]", text: /低于预期/
    token = css_select("[name=subsidy_confirmation]").sole["value"]
    assert_nil policy
    assert_nil Setting.find_by(key: "operations")
    submit(input.merge(days: "2", reason: "调整"), subsidy_confirmation: token)
    assert_response :unprocessable_content
    submit(input, subsidy_confirmation: token)
    assert_response :unprocessable_content
    assert_select ".invalid-feedback", text: /补贴原因/
    assert_nil policy
    submit(input.merge(reason: "单次活动补贴"), subsidy_confirmation: token)
    assert_response :see_other
    risk = changes.sole.details.fetch("subsidy")
    assert_equal @operator.id, risk["admin_id"]
    assert_equal "单次活动补贴", risk["reason"]
    assert_equal [ 24_000, 5200, 800, 0, 22_000, 4889 ], risk["estimates"].first.values_at("fee", "remaining", "gap", "subsidy", "income", "hourly")
    assert_equal 3, policy["settle_days"]
  end

  test "only global operators and super admins can manage settings and history stays scoped" do
    draft = form
    submit(draft)
    log = changes.sole
    get admins_operation_log_path(log)
    assert_response :ok
    assert_select "a[href=?]", admins_commission_settings_path, minimum: 1
    assert_includes response.body, "修改佣金设置"
    sign_in @admin
    second = form.merge(rate: "70")
    get admins_operation_log_path(log)
    assert_response :ok
    submit(second)
    assert_response :see_other
    sign_in @operator
    get admins_operation_log_path(changes.last)
    assert_response :not_found
    old_form = form
    project = edit_form
    grant = Setting.find_by!(key: "admin_user_access:#{@operator.id}")
    grant.update!(settings: grant.settings.merge("user_ids" => [ @buyer.id ]))
    assert Admins::UserAccess.new(@operator).read_commissions?
    assert_raises(Patients::Denied) { CommissionSettings.new(old_form.merge(rate: "0")).save!(@operator) }
    assert_no_difference("changes.count") do
      [ @operator, @desk ].each do |actor|
        sign_in actor
        get admins_commission_settings_path
        assert_response :forbidden
        submit(old_form.merge(rate: "0"))
        assert_response :forbidden
        get admins_operation_log_path(log)
        assert_response :not_found
        patch admins_service_path(@service), params: { service: project }
        assert_response :forbidden
        get admins_root_path
        assert_select "a[href=?]", admins_commission_settings_path, count: 0
      end
    end
    get admins_service_path(@service)
    assert_response :ok
    assert_not_includes response.body, "基础佣金"
    assert_equal 7000, policy["rate_bps"]
  end

  test "expired forms log failures and unrelated admin signatures cannot publish any part" do
    first = form
    sign_in @admin
    submit(first)
    assert_response :unprocessable_content
    prior = form
    sign_in @operator
    submit(first)
    assert_response :see_other
    sign_in @admin
    submit(prior.merge(cost: "10"))
    assert_response :unprocessable_content
    current = form.merge(rate: "50", minutes: "20")
    original = Log.method(:record!)
    begin
      Log.define_singleton_method(:record!) { |**| raise "audit failed" }
      assert_raises(RuntimeError) { CommissionSettings.new(current).save!(@admin) }
    ensure
      Log.define_singleton_method(:record!, original)
    end
    assert_equal 8000, policy["rate_bps"]
    assert_nil Setting.find_by(key: "operations")
    assert_equal 1, changes.count
  end

  test "published terms bind both old appointments and pending quotes, project overrides can return to inheritance" do
    submit(form)
    assert_response :see_other
    old = record(@a, "original")
    old_snapshot = old.checkout.deep_dup
    assert_equal [ 8000, 10_000, 3 ], old.checkout["commission"].values_at("rate_bps", "overtime_bps", "settle_days")
    stale_project = edit_form
    intake = Appointments::Intake.new(@c)
    old_ticket = intake.preview(key: "new", values: @values.merge(patient_id: @foreign.id, patient_version: @foreign.lock_version)).ticket
    submit(form.merge(rate: "65", overtime: "75", days: "1"))
    assert_response :see_other
    assert_raises(Appointments::Pricing::Changed) do
      intake.record!(key: "new", values: @values.merge(patient_id: @foreign.id, patient_version: @foreign.lock_version), ticket: old_ticket)
    end
    patch admins_service_path(@service), params: { service: stale_project }
    assert_response :unprocessable_content
    project = edit_form.merge(commission_mode: "fixed", commission_fixed: "60.01", overtime_rate: "88.88")
    patch admins_service_path(@service), params: { service: project }
    assert_response :see_other
    log = Log.where(action: "service.save").last
    assert_equal "沿用平台 → 固定 60.01 元", OperationLogDetails.for(log).rows.fetch("基础佣金")
    assert_equal "沿用平台 → 88.88%", OperationLogDetails.for(log).rows.fetch("加时佣金")
    assert_equal({ "mode" => "fixed", "fixed_cents" => 6001, "overtime_bps" => 8888 }, @service.reload.rules["commission"])
    fresh = record(@c, "new", patient_id: @foreign.id, patient_version: @foreign.lock_version, service_version: @service.lock_version)
    assert_equal 6001, Appointments::InvitationAccess.estimate(fresh)[:cents]
    assert_equal({ "mode" => "fixed", "fixed_cents" => 6001, "overtime_bps" => 8888, "settle_days" => 1 }, fresh.checkout["commission"])
    patch admins_service_path(@service), params: { service: edit_form.merge(commission_mode: "rate", commission_rate: "50") }
    assert_response :see_other
    assert_equal({ "mode" => "rate", "rate_bps" => 5000 }, @service.reload.rules["commission"])
    patch admins_service_path(@service), params: { service: edit_form }
    assert_response :see_other
    assert_equal policy, PeizhenMarketing.commission(@service.reload, policy)
    assert_equal old_snapshot, old.reload.checkout
    assert_equal 6001, fresh.reload.checkout.dig("commission", "fixed_cents")
    assert_empty Fund.all
  end

  test "a project cannot combine modes or publish a stale or unconfirmed loss" do
    submit(form.merge(rate: "40", cost: "0", reserve: "1"))
    assert_response :see_other
    draft = edit_form
    fixed = draft.merge(commission_mode: "fixed", commission_fixed: "200")
    [ fixed.merge(commission_rate: "1"), draft.merge(commission_rate: "75"), draft.merge(overtime_rate: "100.01"),
      draft.merge(commission_mode: "other"), draft.merge(commission_mode: "fixed") ].each do |invalid|
      patch admins_service_path(@service), params: { service: invalid }
      assert_response :unprocessable_content
    end
    patch admins_service_path(@service), params: { service: fixed }
    assert_response :unprocessable_content
    token = css_select("[name=subsidy_confirmation]").sole["value"]
    assert_select "[data-forecast] .table-mobile-md td[data-label='需补贴']", text: "12"
    assert_select "[data-forecast] [aria-label='佣金收益测算明细']", count: 0
    assert_nil @service.reload.rules["commission"]
    patch admins_service_path(@service), params: { service: fixed.merge(reason: "特殊安排"), subsidy_confirmation: token }
    assert_response :see_other
    patch admins_service_path(@service), params: { service: draft }
    assert_response :unprocessable_content
    assert_equal 20_000, @service.reload.rules.dig("commission", "fixed_cents")
  end

  test "a sold group counts once at its most expensive choice and retaining old settings does not mutate cards" do
    other = Service.create!(name: "复杂检查", price: 30_000, duration: 60, category: @category, location_type: "hospital",
      enabled: true, rules: { no_skill_required: true, requires_presence: true, commission: { mode: "fixed", fixed_cents: 24_000 } })
    group = { title: "任选项目", items: [ @service.code, other.code ], units: 6, durations: { @service.code => 60, other.code => 60 } }
    terms = { name: "陪诊六次卡", activation: "first", price: 162_000, days: 60, groups: { visits: group } }
    offer = MarketingOffer.create!(name: terms[:name], kind: "plan", enabled: true, terms: terms)
    purchase = PassPurchase.create!(user: @buyer, app: @apps.first, marketing_offer: offer, number: SecureRandom.hex, paid: 162_000,
      paid_at: Time.current, state: "paid", snapshot: terms)
    card = PassCard.create!(pass_purchase: purchase, holder: @buyer, activate_by: @at + 1.week)
    submit(form.merge(cost: "8", reserve: "20"), forecast_preview: "1")
    assert_select "[data-forecast] tr", text: /全部用完.*1620.*1440.*180.*132/m
    assert_select "[data-forecast] tr", text: /已售卡待履约.*6 次/
    assert_select "[data-forecast]", text: /1488/
    assert_equal({ "visits" => 6 }, card.reload.remaining)
    assert_equal 162_000, purchase.reload.paid
    assert_nil policy
  end

  test "overtime estimates use the actual unit price and a separate rate without assuming a handling fee" do
    @service.update!(rules: @service.rules.merge("overtime" => { "unit_minutes" => 60, "unit_cents" => 5000 }))
    submit(form.merge(cost: "8", reserve: "20"), forecast_preview: "1")
    assert_select "[data-forecast] tr", text: /加时 60 分钟（未计手续费）.*50.*50.*0/m
    @service.rules["commission"] = { "mode" => "fixed", "fixed_cents" => 500, "overtime_bps" => 3333 }
    terms = { "commission" => { "overtime_bps" => 10_000 }, "operations" => { "forecast" => { "cost_cents" => 800 } } }
    row = PeizhenForecast.new(terms).estimate(@service).last
    assert_equal [ 5000, 1667, 3333, nil, nil ], row.values_at(:paid, :fee, :difference, :remaining, :gap)
    assert_nil policy
    assert_empty Fund.all
  end

  test "changing platform rates does not invalidate signed prices for a fixed project with its own overtime" do
    submit(form)
    patch admins_service_path(@service), params: { service: edit_form.merge(commission_mode: "fixed", commission_fixed: "42", overtime_rate: "0") }
    assert_response :see_other
    input = @values.merge(service_version: @service.reload.lock_version)
    intake = Appointments::Intake.new(@a)
    quote = intake.preview(key: "fixed", values: input)
    assert_not quote.terms.key?("commission")
    submit(form.merge(rate: "10", overtime: "20"))
    assert_response :see_other
    order = intake.record!(key: "fixed", values: input, ticket: quote.ticket)
    assert_equal [ 4200, 0, 3 ], order.checkout["commission"].values_at("fixed_cents", "overtime_bps", "settle_days")
    assert_not order.checkout["commission"].key?("rate_bps")
  end

  test "zero rates are independent and projects round each new signed order to a cent" do
    submit(form.merge(rate: "0", overtime: "0"))
    project = edit_form.merge(commission_mode: "rate", commission_rate: "50", price: "10.01")
    patch admins_service_path(@service), params: { service: project }
    assert_response :see_other
    row = record(@a, "round", service_version: @service.reload.lock_version)
    assert_equal 501, Appointments::InvitationAccess.estimate(row)[:cents]
    assert_equal 0, row.checkout.dig("commission", "overtime_bps")
    assert_equal 0, policy["rate_bps"]
    get admins_service_path(@service)
    assert_response :ok
    assert_select "dd", text: "50%"
  end

  test "a legacy partial update keeps project overrides, and app restrictions block direct access" do
    terms = { "mode" => "fixed", "fixed_cents" => 11_000, "overtime_bps" => 9800 }
    @service.update!(rules: @service.rules.merge("commission" => terms))
    old = edit_form.except(:commission_revision, :commission_mode, :overtime_rate)
    patch admins_service_path(@service), params: { service: old.merge(name: "修改名称") }
    assert_response :see_other
    assert_equal terms, @service.reload.rules["commission"]
    [ @operator, @admin ].each do |actor|
      sign_in actor
      draft = form
      scope = Setting.find_by!(key: "admin_user_access:#{actor.id}")
      scope.update!(settings: scope.settings.merge("app_ids" => [ @apps.first.id ]))
      get admins_commission_settings_path
      assert_response :forbidden
      submit(draft)
      assert_response :forbidden
      assert_raises(Patients::Denied) { CommissionSettings.new(draft).save!(actor) }
    end
    assert_nil policy
  end

  private

  def changes = Log.where(action: CommissionSettings::ACTION)
  def policy = Setting.find_by(key: "commission")&.settings

  def form
    get admins_commission_settings_path
    assert_response :ok
    (CommissionSettings::FIELDS.keys + [ "revision" ]).to_h do |key|
      [ key.to_sym, css_select("#commission_settings_#{key}").sole["value"].to_s ]
    end
  end

  def submit(values, **params)
    patch admins_commission_settings_path, params: params.merge(commission_settings: values)
  end

  def edit_form
    get edit_admins_service_path(@service)
    assert_response :ok
    @service.reload
    { name: @service.name, category_id: @category.id, price: @service.yuan, state: "selling", sort: 0, duration: @service.duration.to_s,
      location_type: "hospital", requires_presence: "1", no_skill_required: "1", lock_version: @service.lock_version.to_s,
      commission_revision: css_select("#service_commission_revision").sole["value"], commission_mode: "inherit", overtime_rate: "" }
  end
end
