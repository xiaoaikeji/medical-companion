require "test_helper"
%w[appointment_setup appointment_benefits appointment_arrival appointment_cash wechat_http_test wechat_pay_protocol
  appointment_service].each { |name| require_relative "../support/#{name}" }

class SharedTasksTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.zone.local(2026, 12, 13, 9) }
  include AppointmentService

  setup do
    sign_in @desk
    @operator = create_authorized_admin!(username: "tasks_ops", role: "operator")
    Setting.create!(key: "commission", settings: { rate_bps: 8000, overtime_bps: 10000, settle_days: 1 })
  end

  test "one appointment, three distinct anchors, no claims or sensitive summaries, independent resolution and stale page" do
    three_tasks
    before = [ version, Log.count, Fund.count ]
    get admins_root_path
    assert_response :ok
    assert_select "[data-task] strong", text: "1", count: 3
    assert_select "[data-admin-chart]", count: 0
    assert_no_secrets
    filters = { app_id: @row.app_id, q: @row.order_no }
    get admins_tasks_path(filters)
    assert_response :ok
    assert_select "tbody tr", count: 3
    # Business numbers never split in the middle; the cell may wrap below its label instead.
    assert_select "tbody td:nth-child(4) > span.text-nowrap", text: @row.order_no, count: 3
    assert_select "tbody td:nth-child(4).text-break", count: 0
    assert_match "no-store", response.headers["Cache-Control"]
    assert_no_secrets
    ids = [ "complaint-#{@claim['no']}", "low-#{@review[:id]}", "appeal-#{@appeal['no']}" ]
    links = css_select("tbody a").map { |a| a["href"] }
    assert_equal ids.sort, links.map { |url| URI(url).fragment }.sort
    links.each do |url|
      get url
      assert_response :ok
      assert_select "##{URI(url).fragment}", count: 1
      assert_select "a[href=?]", admins_tasks_path(**filters, desk: "all"), text: "返回共享待办"
    end
    assert_equal before, [ version, Log.count, Fund.count ]
    get admins_tasks_path(q: @appeal["no"])
    assert_select "tbody tr", count: 1
    assert_select "tbody", text: /评价申诉/
    args = { id: @review[:id], order_version: version, version: 1, step: "accept", checked: "1",
      no: @appeal["no"], original_version: 1 }
    post review_case_admins_order_path(@row, **filters, desk: "appeal"), params: { review_case: args }
    assert_redirected_to admins_order_path(@row, **filters, desk: "appeal", anchor: ids.last)
    follow_redirect!
    assert_select "##{ids.last}", text: /处理中/
    decision = args.merge(step: "keep", basis: "核对履约时间", reply: "维持现状", order_version: version)
    post review_case_admins_order_path(@row, desk: "appeal"), params: { review_case: decision }
    assert_response :see_other
    sign_in @operator
    assert_no_difference("Log.count") do
      post review_case_admins_order_path(@row, desk: "appeal"), params: { review_case: decision }
    end
    follow_redirect!
    assert_select "##{ids.last}", text: /已办结/
    assert_select "##{ids.last}", text: /维持现状/
    get admins_tasks_path
    assert_equal ids.first(2).sort, css_select("tbody a").map { |a| URI(a["href"]).fragment }.sort
    get admins_root_path
    assert_select "[data-task=appeal] strong", text: "0"
    assert_select "[data-dashboard=operations]"
    assert_select "[data-admin-chart]", count: 0
    get admins_order_path(@row)
    assert_select "a", text: "返回预约订单"
  end

  test "each complaint counted once, both snapshot deadlines and progress checked on the same item" do
    @row = booked
    first = complain("one")
    travel 24.hours
    assert_summary(1, 1)
    other = complain("two")
    travel 48.hours
    assert_summary(2, 2)
    assert_delays(2, 2, 1)
    get admins_tasks_path(desk: "complaint", delay: "feedback")
    assert_select "tbody", text: /#{first["no"]}/
    refute_includes response.body, other["no"]
    assert_select "tbody [data-label=办理时限] .text-danger", count: 2
    respond(first, "reply")
    assert_delays(2, 1, 1)
    respond(first, "progress")
    assert_summary(2, 1)
    assert_delays(1, 1, 0)
    Appointments::Complaint.withdraw!(@a, @row.id, no: other["no"], order_version: version, version: 1)
    assert_summary(1, 0)
    respond(first, "close")
    assert_summary(0, 0)
    get admins_tasks_path
    assert_select "table", count: 0
    assert_select ".empty-title", text: "暂无待办"
  end

  test "original apps, buyer intersections, duplicate names and revocation apply to every old entry" do
    three_tasks
    old = @row
    old_url = admins_order_path(old, desk: "low", app_id: old.app_id)
    @apps.last.update!(nickname: @apps.first.nickname)
    @row = record(@b, "second", at: @at.tomorrow, service_version: @service.lock_version)
    complain("later")
    assert_summary(2, 0)
    get admins_tasks_path(app_id: @apps.last.id)
    assert_select "tbody tr", count: 1
    assert_select "tbody", text: /#{@row.order_no}/
    assert_select "tbody", text: /##{@apps.last.id}/
    refute_includes response.body, old.order_no
    grant = Setting.find_by!(key: "admin_user_access:#{@desk.id}")
    grant.update!(settings: grant.settings.merge("app_ids" => [ @apps.last.id ]))
    assert_summary(1, 0)
    get admins_tasks_path(app_id: @apps.first.id)
    assert_response :not_found
    get old_url
    assert_response :not_found
    grant.update!(settings: grant.settings.merge("user_ids" => [ @other.id ]))
    assert_summary(0, 0)
    get admins_tasks_path
    refute_includes response.body, @row.order_no
    grant.destroy!
    get admins_root_path
    assert_response :ok
    assert_select "[data-task]", count: 0
    get admins_tasks_path
    assert_response :forbidden
    get old_url
    assert_response :forbidden
    assert_no_difference("Log.count") do
      post review_case_admins_order_path(old, desk: "low"), params: { review_case: { step: "finish" } }
      assert_response :forbidden
    end
  end

  test "one follow-up per direction survives editing and a privacy hold, with no private text" do
    three_tasks
    reverse = as_worker do
      Appointments::Reviews.submit!(@session, @row.id, direction: 2, rating: 3, version: 0, key: "internal")
    end
    Appointments::Reviews.submit!(@a, @row.id, direction: 1, rating: 5, version: 1, key: "edit", content: "待核私密信息")
    Appointments::Reviews.moderate!(@desk, @row.id, review_id: @review[:id], order_version: version, version: 2,
      step: "hide", checked: "1", reason: "隐藏核实原因")
    get admins_tasks_path(desk: "low")
    assert_select "tbody tr", count: 2
    assert_equal [ @review[:id], reverse[:id] ].map { |id| "low-#{id}" }.sort,
      css_select("tbody a").map { |a| URI(a["href"]).fragment }.sort
    get admins_tasks_path
    assert_select "tbody tr", count: 4
    refute_includes response.body, "待核私密信息"
    refute_includes response.body, "隐藏核实原因"
    get admins_root_path
    assert_select "[data-task=low] strong", text: "2"
    assert_select "[data-task=appeal] strong", text: "1"
  end

  test "paging stays on the same list and falls back after last item leaves" do
    @row = booked
    claims = 21.times.map do |i|
      travel 1.second
      complain("c#{i}")
    end
    filters = { desk: "complaint", page: 2, q: @row.order_no, app_id: @row.app_id }
    get admins_tasks_path(**filters, limit: 200)
    assert_select "tbody tr", count: 1
    url = css_select("tbody a").sole["href"]
    assert_equal "complaint-#{claims.last['no']}", URI(url).fragment
    get url
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    post complaint_review_admins_order_path(@row, filters), params: { complaint_review: { step: "close",
      no: claims.last["no"], order_version: version, version: 1, reply: "已核实", internal_note: "核实排班", checked: "1" } }
    assert_response :see_other
    follow_redirect!
    assert_select "a[href=?]", admins_tasks_path(filters), text: "返回共享待办"
    get admins_tasks_path(filters)
    assert_redirected_to admins_tasks_path(filters.merge(page: 1))
    follow_redirect!
    assert_select "tbody tr", count: 20
    assert_select ".pagination", count: 0
  end

  private

  def three_tasks
    serving(cash: true)
    travel_to @at + 5.hours
    as_worker { Appointments::Completion.submit!(@session, @row.id, **current(@row.reload)) }
    Appointments::Completion.confirm!(@a, @row.id, version: version)
    @review = Appointments::Reviews.submit!(@a, @row.id, direction: 1, rating: 1, version: 0, key: "low")
    @appeal = as_worker do
      Appointments::ReviewAppeal.request!(@session, @row.id, review_id: @review[:id], version: 1, reason: "核对早班情况")
    end
    @claim = complain("original")
  end

  def complain(key)
    Appointments::Complaint.request!(@a, @row.id, key: key, version: version, type: "其他", description: "需要核实沟通情况")
  end

  def respond(claim, step)
    task = Appointments::ComplaintCase.find!(@row.reload, claim["no"])
    Appointments::Complaint.handle!(@desk, @row.id, no: claim["no"], order_version: version, version: task.item["version"],
      step: step, checked: "1", reply: "已核实", next_step: ("下周再联系" if step == "progress"),
      internal_note: "与双方核实", refund_no: nil)
  end

  def assert_summary(count, overdue)
    get admins_root_path
    assert_response :ok
    assert_select "[data-task=complaint] strong", text: count.to_s
    assert_select "a[href=?]", admins_tasks_path(desk: "complaint", delay: "overdue"),
      count: overdue.positive? ? 1 : 0, text: /其中 #{overdue} 件已超时/
  end

  def assert_delays(*totals)
    Admins::SharedTasks::DELAYS.keys.zip(totals).each do |key, expected|
      get admins_tasks_path(desk: "complaint", delay: key)
      assert_response :ok
      assert_select "tbody tr", count: expected
    end
  end

  def assert_no_secrets
    [ "需要核实沟通情况", "核对早班情况", @patient.phone, @patient.name, @taker.phone, @taker.name,
      "attachment_ids", "internal_note" ].each { |text| refute_includes response.body, text }
  end
end
