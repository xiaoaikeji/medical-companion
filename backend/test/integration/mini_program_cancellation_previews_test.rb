require "test_helper"
require "active_record/testing/query_assertions"
require_relative "../support/mini_program_staff_orders"

class MiniProgramCancellationPreviewsTest < ActionDispatch::IntegrationTest
  include ActiveRecord::Assertions::QueryAssertions
  include MiniProgramStaffOrders

  PREVIEW = "account/cancellation/preview"
  CONFIRM = "account/cancellation/benefits/confirm"
  setup do
    prepare_staff
    @app = @apps.first
    @auth = auth(@buyer, @app)
    @ledger = Points::Ledger.new(@buyer)
  end

  test "no obligations never authorizes an application, withdrawal, waiver or account mutation" do
    before = unchanged
    @capture = true
    result = preview
    @capture = false
    assert_equal [ "none_seen", "none" ], [ result.dig("check", "screen"), result.dig("check", "progress", "request_status") ]
    assert_equal "unavailable", result["next_step"]
    assert_empty result["free_coupons"]
    assert_original(result)
    confirm({ confirmation: "a" * 64, points: 0, coupon_ids: [] }, status: :conflict)
    assert_equal before, unchanged
    %w[account/cancellation account/cancellation/submit account/cancellation/withdraw].each do |path|
      assert_raises(ActionController::RoutingError) do
        Rails.application.routes.recognize_path(staff_path(path, @app), method: :post)
      end
    end
  end

  test "all unexpired free coupons and actual available points can be checked twice with no business writes" do
    @buyer.update!(login_profile: { subscriptions: { private: "private" } })
    first = voucher(100)
    later = future_coupon
    grant_points(80)
    before = unchanged
    @capture = true
    result = preview
    assert_equal "review_benefits", result["next_step"]
    assert_equal [ "available", "future" ], result["free_coupons"].pluck("status")
    assert_equal [ first.id, later.id ], result["free_coupons"].pluck("id")
    assert_equal [ 100, 350 ], result["free_coupons"].pluck("discount")
    assert_equal 80, result.dig("check", "benefits", "available_points")
    input = selection(result)
    reviewed = confirm(input)
    @capture = false
    assert_equal reviewed, confirm(input)
    assert_equal result["check"], reviewed["check"]
    assert_equal result["free_coupons"], reviewed["free_coupons"]
    assert_original(result)
    assert_equal before, unchanged
    assert_equal [ "available" ], Coupon.where(user: @buyer).distinct.pluck(:state)
    assert_equal 80, @buyer.reload.points
    refute @buyer.login_profile.key?("cancellation_request")
  end

  test "coupon only and points only require exactly the displayed rights, never a blanket flag" do
    original = voucher
    @capture = true
    input = selection(preview)
    assert_equal 0, input[:points]
    confirm(input)
    @capture = false
    confirm(input.merge(coupon_ids: []), status: :conflict)
    confirm(input.merge(points: 1), status: :conflict)
    travel 3.days do
      grant_points(92)
      @capture = true
      other = selection(preview)
      assert_equal [ [], 92 ], other.values_at(:coupon_ids, :points)
      confirm(other)
      @capture = false
      confirm(input, status: :conflict)
      confirm(other.merge(points: 0), status: :conflict)
      assert_equal "available", original.reload.state
      assert_equal "expired", original.status
    end
  end

  test "pending and manual review display their original progress and retain all rights even on repeated reads" do
    voucher
    grant_points(19)
    %w[pending review rejected done].each do |status|
      record_request(status)
      before = unchanged
      @capture = true
      result = preview
      @capture = false
      assert_equal status, result.dig("check", "progress", "request_status")
      expected = { "pending" => "progress", "review" => "progress", "rejected" => "review_benefits", "done" => "support" }
      assert_equal expected.fetch(status), result["next_step"]
      assert_original(result)
      assert_equal result, preview
      assert_equal before, unchanged
    end
    @buyer.update!(login_profile: { cancellation_request: { no: "private", status: "pending" } })
    result = preview
    assert_equal "unknown", result.dig("check", "progress", "request_status")
    assert_equal "support", result["next_step"]
  end

  test "booking work on either side and open paid assets take precedence over free benefits" do
    voucher
    saved = selection(preview)
    staff_booking
    @capture = true
    buyer = preview
    worker = preview(headers: @headers, app: @program)
    @capture = false
    assert_equal "resolve", buyer["next_step"]
    assert_equal "resolve", worker["next_step"]
    assert_includes buyer.dig("check", "issues").pluck("code"), "buyer_orders"
    assert_includes worker.dig("check", "issues").pluck("code"), "staff_orders"
    refute_includes worker.to_json, @row.order_no
    confirm(saved, status: :conflict)
    pass_card
    @capture = true
    report = preview
    @capture = false
    assert_equal "support", report["next_step"]
    assert_includes report.dig("check", "issues").pluck("code"), "remaining_pass"
  end

  test "only free assets qualify and a release of an equal number of points changes the original selection" do
    grant_points(100)
    first = selection(preview)
    hold = @ledger.hold!(key: "held", source: "service", number: "hold", amount: 60, deadline: 10.minutes.from_now)
    @capture = true
    blocked = preview
    @capture = false
    assert_equal "resolve", blocked["next_step"]
    assert_equal [ 40, 60 ], blocked.dig("check", "benefits").values_at("available_points", "held_points")
    confirm(first, status: :conflict)
    @ledger.settle!(key: "release", hold: hold, outcome: :closed)
    assert_equal 100, @buyer.reload.points
    fresh = selection(preview)
    assert_not_equal first[:confirmation], fresh[:confirmation]
    confirm(first, status: :conflict)
    confirm(fresh)
    hold = @ledger.hold!(key: "second", source: "service", number: "spend", amount: 100, deadline: 10.minutes.from_now)
    @ledger.settle!(key: "used", hold: hold, outcome: :paid, paid_at: hold.created_at)
    grant_points(100)
    confirm(fresh, status: :conflict)
    assert_equal 100, @buyer.reload.points
  end

  test "new liabilities and a changed application invalidate a previously matched list without changing progress" do
    credit = grant_points(100)
    input = selection(preview)
    record_request("pending")
    confirm(input, status: :conflict)
    assert_equal "progress", preview["next_step"]
    record_request("rejected")
    confirm(input, status: :conflict)
    input = selection(preview)
    hold = @ledger.hold!(key: "held", source: "service", number: "hold", amount: 75, deadline: 10.minutes.from_now)
    @ledger.settle!(key: "use", hold: hold, outcome: :paid, paid_at: hold.created_at)
    @ledger.revoke!(key: "take", grant: credit, number: "return", amount: 100, remark: "虚构退回")
    @capture = true
    debt = preview
    @capture = false
    assert_equal [ "support", -75 ], [ debt["next_step"], debt.dig("check", "benefits", "points") ]
    confirm(input, status: :conflict)
    assert_equal "rejected", @buyer.reload.login_profile.dig("cancellation_request", "status")
  end

  test "same count, face value or free status does not allow substitutions, hidden selection or a stale coupon" do
    first = voucher
    second = voucher
    initial = selection(preview)
    confirm(initial.merge(coupon_ids: [ first.id ]), status: :conflict)
    confirm(initial.merge(coupon_ids: [ first.id, second.id + 1 ]), status: :conflict)
    confirm(initial.merge(coupon_ids: [ first.id, first.id ]), status: :bad_request)
    confirm(initial.merge(coupon_ids: initial[:coupon_ids].reverse), status: :bad_request)
    first.update!(state: "held", order_number: "261229111111")
    assert_equal "resolve", preview["next_step"]
    first.update!(state: "used")
    replacement = voucher
    current = selection(preview)
    assert_equal [ second.id, replacement.id ], current[:coupon_ids]
    confirm(initial.merge(coupon_ids: current[:coupon_ids]), status: :conflict)
    confirm(current)
    travel 3.days do
      confirm(current, status: :conflict)
      assert_equal "unavailable", preview["next_step"]
    end
  end

  test "damaged coupon, ledger or withdrawal policy cannot produce an empty waiver" do
    bad = future_coupon(name: nil)
    @capture = true
    report = preview
    @capture = false
    assert_equal [ "support", nil, nil ], report.values_at("next_step", "free_coupons", "confirmation")
    assert_equal 1, report.dig("check", "benefits", "coupons")
    bad.update!(state: "used", order_number: "261229222222")
    voucher
    @buyer.update!(points: 12)
    assert_equal "support", preview["next_step"]
    @buyer.update!(points: 0)
    Setting.create!(key: "withdrawal", settings: { min_cents: "private" })
    result = preview
    assert_equal "support", result["next_step"]
    assert_nil result.dig("check", "funds", "available_cents")
  end

  test "current app, login revision and original account stay bound even on an identical menu" do
    grant_points(10)
    input = selection(preview)
    alternate = auth(@buyer, @program)
    another = auth(@other, @app)
    new_login = auth(@buyer, @app)
    preview(headers: {}, status: :unauthorized)
    preview(headers: @auth.except("X-Role-Version"), status: :conflict)
    preview(app: @program, status: :unauthorized)
    confirm(input, headers: alternate, app: @program, status: :conflict)
    confirm(input, headers: another, status: :conflict)
    confirm(input, headers: new_login, status: :conflict)
    confirm(input, headers: new_login.merge(@auth.slice("X-Role-Version")), status: :conflict)
    confirm(input, headers: @auth.except("X-Role-Version"), status: :conflict)
    confirm(selection(preview(headers: alternate, app: @program)), headers: alternate, app: @program)
    MiniProgramSession.new(@app, @auth["Authorization"].delete_prefix("Bearer ")).revoke!
    confirm(input, status: :unauthorized)
    @buyer.update!(status: "disabled")
    preview(headers: new_login, status: :forbidden)
    @app.update!(status: "disabled")
    preview(headers: another, status: :forbidden)
  end

  test "switching out of staff mode and back never restores a prior comparison or changes either role" do
    Points::Ledger.new(@worker).grant!(key: "staff", source: "service", number: "job", app: @program,
      amount: 70, remark: "虚构赠分")
    initial = selection(preview(headers: @headers, app: @program))
    confirm(initial, headers: @headers, app: @program)
    user = switch(@token, "user")
    confirm(initial, headers: user, app: @program, status: :conflict)
    staff = switch(@token)
    confirm(initial, headers: @headers, app: @program, status: :conflict)
    confirm(initial, headers: staff, app: @program, status: :conflict)
    confirm(selection(preview(headers: staff, app: @program)), headers: staff, app: @program)
    assert_equal 70, @worker.reload.points
    assert_equal "staff", MiniProgramRole.new(@binding.reload, @token).state[:role]
  end

  test "strict JSON filters selection material and never accepts identity, verification or waiver flags" do
    voucher
    input = selection(preview)
    [ { user_id: @other.id }, { app_id: @program.id }, { confirmed: true }, { proof: "private" },
      { verification: true }, { code: "private" }, { waived: true }, { can_submit: true }, { reason: "private" },
      { role: "staff" }, { no: "261228000001" }, { status: "done" } ].each do |extra|
      exercise(PREVIEW, extra, status: :bad_request)
      confirm(input.merge(extra), status: :bad_request)
    end
    [ nil, "0", -1, 1.25, 2**53, true ].each { |v| confirm(input.merge(points: v), status: :bad_request) }
    [ nil, 0, [ nil ], [ 0 ], [ 1.0 ], [ "1" ], [ 2**53 ] ].each { |v| confirm(input.merge(coupon_ids: v), status: :bad_request) }
    [ nil, "a", 12, "A" * 64 ].each { |v| confirm(input.merge(confirmation: v), status: :bad_request) }
    input.each_key { |key| confirm(input.except(key), status: :bad_request) }
    confirm(input.merge(confirmation: "a" * 64), status: :conflict)
    post staff_path(PREVIEW, @app) + "?id=1", params: {}, as: :json, headers: @auth
    assert_response :bad_request
    post staff_path(CONFIRM, @app), params: input.to_json.sub("{", '{"points":0,'),
      headers: @auth.merge("Content-Type" => "application/json")
    assert_response :bad_request
    post staff_path(PREVIEW, @app), params: "", headers: @auth
    assert_response :bad_request
    captures = []
    handler = ->(event) { captures << event.payload[:params].slice("confirmation", "points", "coupon_ids") }
    ActiveSupport::Notifications.subscribed(handler, "start_processing.action_controller") { confirm(input) }
    assert_equal [ { "confirmation" => "[FILTERED]", "points" => "[FILTERED]", "coupon_ids" => "[FILTERED]" } ], captures
  end

  private

  def auth(user, app)
    identity = UserApp.for_app(app).find_by!(user: user)
    token = token_for(identity)
    headers_for(token).merge("X-Role-Version" => MiniProgramRole.new(identity.reload, token).state[:role_version])
  end

  def future_coupon(name: "未来券")
    offer = MarketingOffer.create!(name: "示例权益", kind: "coupon", enabled: true, terms: {})
    Coupon.create!(user: @buyer, app: @program, marketing_offer: offer, state: "available", source: "claim",
      starts_at: 1.day.from_now, expires_at: 3.days.from_now,
      snapshot: { name: name, scope: "all", minimum: 6000, discount: 350, points: false, secret: "private" })
  end

  def record_request(status)
    @buyer.reload.update!(login_profile: { cancellation_request: { no: "261227000023", status: status,
      requested_at: 1.day.ago.iso8601(6), reason: "private", contact: "secret" } })
  end

  def unchanged
    [ @buyer.reload.attributes, UserApp.where(user: @buyer).order(:id).map(&:attributes),
      Coupon.where(user: @buyer).order(:id).map(&:attributes), PointOperation.where(user: @buyer).order(:id).map(&:attributes),
      MarketingEvent.count, Fund.count, Order.count, Log.count ]
  end

  def selection(report)
    { coupon_ids: report.fetch("free_coupons").pluck("id"), points: report.dig("check", "benefits", "available_points"),
      confirmation: report.fetch("confirmation") }
  end

  def assert_original(report)
    get staff_path("account/cancellation/check", @app), headers: @auth
    assert_response :ok
    assert_equal response.parsed_body, report.fetch("check")
    get staff_path("account/cancellation/progress", @app), headers: @auth
    assert_response :ok
    assert_equal response.parsed_body, report.dig("check", "progress")
  end

  def preview(**options) = exercise(PREVIEW, {}, **options)
  def confirm(body, **options) = exercise(CONFIRM, body, **options)

  def exercise(action, body, headers: @auth, app: @app, status: :ok)
    assert_no_queries_match(/\A\s*(?:INSERT|UPDATE|DELETE)\b/i) do
      post staff_path(action, app), headers: headers, params: body, as: :json
    end
    assert_response status
    assert_includes response.headers["Cache-Control"], "no-store"
    refute_match(/private|secret|reason"|user_id|openid|patient|identity|phone|mobile|document|ticket|credential|role_version|subscriptions|authorization|SPECIMEN|TEST-ONLY/i, response.body)
    return unless status == :ok
    result = response.parsed_body
    assert_equal %w[can_withdraw check confirmation free_coupons next_step selection_checked submitted waived], result.keys.sort
    assert_equal [ false, false, false ], result.values_at("submitted", "waived", "can_withdraw")
    assert_equal false, result.dig("check", "progress", "can_submit")
    assert_equal "active", result.dig("check", "progress", "account_status")
    assert_equal action == CONFIRM, result.fetch("selection_checked")
    assert_equal "unavailable", result["next_step"] if action == CONFIRM
    if result["next_step"] == "review_benefits"
      assert_match(/\A[0-9a-f]{64}\z/, result.fetch("confirmation"))
    else
      assert_nil result.fetch("confirmation")
    end
    result["free_coupons"]&.each do |coupon|
      assert_equal %w[discount expires_at id minimum name points scope starts_at status], coupon.keys.sort
    end
    result
  end
end
