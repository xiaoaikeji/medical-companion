module ReceiptTaskChecks
  def receipt_tasks
    Admins::SharedTasks.new(Admins::UserAccess.new(@desk.reload))
  end

  def assert_receipt_progress(*expected)
    rows = receipt_tasks.list(desk: "all").select(&:task_progress)
    assert_equal expected.sort, rows.map(&:task_progress).sort
    totals = receipt_tasks.summary
    Admins::ReceiptTasks::KINDS.each_key do |kind|
      assert_equal rows.count { |r| r.task_kind == kind }, totals.fetch(kind)
    end
    rows
  end

  def check_receipt_link(kind, issue, number, anchor)
    sign_in @desk
    context = { desk: kind, issue: issue, app_id: @row.app_id, q: number }
    get admins_tasks_path(context)
    assert_response :ok
    assert_select "tbody tr", count: 1
    if number.match?(/\A\d{20}\z/)
      assert_select "td.marketing-summary[data-label='订单']", text: /\A\d{12}\z/
      assert_select "td[data-label='编号']:not(.marketing-summary)", text: number
    end
    link = css_select("tbody a").first["href"]
    assert_equal anchor, URI(link).fragment
    get link
    assert_response :ok
    assert_select "##{anchor}", count: 1
    assert_select "a[href=?]", admins_tasks_path(context), text: "返回共享待办"
    link
  end
end
