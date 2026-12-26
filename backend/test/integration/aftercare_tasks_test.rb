require "test_helper"
require_relative "../support/receipt_task_checks"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |file| require_relative "../support/#{file}" }

class AftercareTasksTest < ActionDispatch::IntegrationTest
  include ReceiptTaskChecks
  include AppointmentService
  Flow = Appointments::Completion
  Extra = Appointments::OvertimeRefund
  Review = Appointments::OvertimeRefundReview
  Refund = Appointments::ServiceRefund

  setup do
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 3 })
    sign_in @desk
  end

  test "each segment remains distinct from the service refund and uses the original order and search" do
    split
    rows = assert_receipt_progress("gap", "gap")
    assert_equal [ "extra-#{@first.id}", "extra-#{@last.id}" ].sort, rows.map(&:task_section).sort
    assert_equal [ @row.id ], rows.map(&:target_id).uniq
    numbers = [ @first, @last ].map do |segment|
      plan = Extra.preview(@a, @row.id, segment: segment.id)
      Extra.request!(@b, @row.id, segment: segment.id, ticket: plan.fetch("ticket"), reason: "核对本段")["refund_no"]
    end
    request = Refund.preview(@a, @row.id, requested_cents: 1000)
    service = Refund.request!(@a, @row.id, ticket: request["ticket"], reason: "核对本单")["refund_no"]
    assert_receipt_progress
    filters = { desk: "aftercare", app_id: @row.app_id, q: @row.order_no }
    snapshot = [ @row, @first, @last ].map { |row| row.reload.attributes }
    assert_no_difference [ "Log.count", "Fund.count" ] do
      get admins_root_path
      assert_select "[data-task=aftercare] strong", text: "3"
      get admins_tasks_path(filters)
      links = css_select("tbody a").map { |a| a["href"] }
      expected = numbers.map { |n| "extra-refund-#{n}" } + [ "service-refund-#{service}" ]
      assert_equal expected.sort, links.map { |url| URI(url).fragment }.sort
      links.each do |url|
        assert_equal admins_order_path(@row), URI(url).path
        get url
        assert_response :ok
        assert_select "##{URI(url).fragment}"
        assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
      end
    end
    assert_equal snapshot, [ @row, @first, @last ].map { |row| row.reload.attributes }

    get admins_tasks_path(filters.merge(issue: "overtime", q: @last.order_no))
    assert_select "tbody tr", count: 1, text: /#{numbers.last}/
    opts = { segment: @first.id, number: numbers.first, decision: "reject" }
    ticket = Review.preview(@desk, @row.id, **opts).ticket
    Review.decide!(@desk, @row.id, **opts, ticket: ticket, note: "已核实本次服务")
    assert_raises(Catalog::Error) { Review.decide!(@desk, @row.id, **opts, ticket: ticket, note: "重复") }
    get admins_tasks_path(filters)
    assert_select "tbody tr", count: 2
    assert_select "tbody", text: /#{numbers.last}/
    assert_select "tbody", text: /#{service}/
    assert_not_includes response.body, numbers.first
  end

  test "account groups the unresolved offsets after filtering and only closes the one reviewed" do
    adjustments
    sign_in @desk
    get admins_root_path
    assert_select "[data-task=membership] strong", text: "1"
    get admins_tasks_path(desk: "membership")
    assert_select "tbody tr", count: 1, text: /关联 2 笔/
    get css_select("tbody a").first["href"]
    assert_response :ok
    assert_select "section.card", text: /待复核.*#{@buyer.user_no}.*当前等级/m do
      assert_select ".avatar-lg", count: 1
      assert_select "[id^=membership-review-]", count: 2
    end
    filters = { desk: "membership", app_id: @apps.last.id, q: @second.number }
    get admins_tasks_path(filters)
    link = css_select("tbody a").first["href"]
    assert_equal "membership-review-#{@second.id}", URI(link).fragment
    get link
    assert_response :ok
    assert_not_includes response.body, @first.number
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    args = { review: { number: @second.number, choice: "keep", reason: "核对实际进度",
      token: css_select("input[name='review[token]']").first["value"] } }
    path = review_admins_user_membership_path(@buyer, filters)
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    original = grant.settings.deep_dup
    grant.update!(settings: original.merge("app_ids" => [ @apps.first.id ]))
    get link
    assert_response :not_found
    post path, params: args
    assert_response :forbidden
    assert @second.reload.data["follow_up"]
    grant.update!(settings: original)
    post path, params: args
    assert_redirected_to admins_tasks_path(filters)
    assert_not @second.reload.data["follow_up"]
    assert @first.reload.data["follow_up"]
    get admins_tasks_path(desk: "membership")
    assert_select "tbody tr", count: 1, text: /#{@first.number}/
    get link
    assert_response :not_found
    post path, params: args
    assert_response :forbidden
    assert @first.reload.data["follow_up"]
  end

  private

  def adjustments
    admin = create_authorized_admin!(username: "level_operator", role: "super_admin")
    levels = %w[silver gold].each_with_index.map do |code, i|
      { "code" => code, "name" => %w[银卡 金卡][i], "enabled" => true, "rank" => i + 1,
        "auto" => true, "count" => i + 1, "amount" => (i + 1) * 5000, "plan" => "plan-#{code}", "price" => (i + 1) * 3900 }
    end
    Memberships::Rules.publish!(actor: admin, version: Memberships::Rules.current.version,
      basis: "count", mode: "difference", levels: levels, reason: "会员进度核验")
    originals = @apps.map do |app|
      number = BusinessNumber.generate
      PeizhenMemberships.completed!(buyer: @buyer, app: app, number: number, kind: "service", paid_cents: 29800, completed: true)
      number
    end
    @first, @second = originals.map do |original|
      number = Payments.generate_number
      PeizhenMemberships.request_refund!(buyer: @buyer, original: original, number: number, cents: 29800)
      PeizhenMemberships.resolve_refund!(buyer: @buyer, number: number, outcome: "success", cents: 29800)
      MembershipRecord.find_by!(user: @buyer, number: number)
    end
  end

  def split
    serving(cash: true)
    @first = settle(reserve, setup: false)
    @last = settle(reserve, setup: false)
    travel_to @first.scheduled_at
    enter(@first)
    travel 10.minutes
    as_worker { Flow.interrupt!(@session, @row.id, **current(@row.reload), reason: "双方确认无法继续") }
    review(@last, "unused")
    review(@first, "partial")
    args = { checks: %w[parties service], note: "已向双方核对实际情况" }
    Flow.handle!(@desk, @row.id, version: version, decision: "extra", segment: @first.id, refund: "35", commission: "20", **args)
    Flow.handle!(@desk, @row.id, version: version, decision: "partial", refund: "0", commission: "95", **args)
  end
end
