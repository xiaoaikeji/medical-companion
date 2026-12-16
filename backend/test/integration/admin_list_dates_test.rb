require "test_helper"

class AdminListDatesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in Admin.create!(username: "date_filters", role: "super_admin")
  end

  test "invalid search dates keep the filters without rendering results or a false empty state" do
    [
      [ admins_payment_records_path, "record-range", { q: "check" } ],
      [ admins_refund_records_path, "record-range", { status: "processing" } ],
      [ admins_operation_logs_path, "log-date-range", { status: "failed" } ],
      [ admins_system_logs_path, "system-range", { source: "user" } ]
    ].each do |path, id, filters|
      { "2026-02-29" => "日期不存在，请重新选择", "abc" => "请填写有效日期或起止范围",
        "2026-12-30 至 2026-12-01" => "结束日不能早于开始日" }.each do |input, reason|
        get path, params: filters.merge(date_range: input, page: 20)
        assert_response :unprocessable_content
        assert_select "form[data-date-search] input##{id}[aria-invalid=true][value=?][aria-describedby=?]", input, "#{id}-error"
        filters.each { |key, value| assert_select "form input[name=?][value=?]", key.to_s, value }
        assert_select ".list-feedback", count: 1
        assert_select ".list-feedback a[href=?]", "##{id}"
        assert_select ".list-feedback ##{id}-error", text: reason
        assert_select "form a", text: /重置筛选/
        assert_select ".empty-title, .pagination, tbody tr, .list-date .invalid-feedback", count: 0
      end

      get path, params: filters.merge(date_range: "2026-12-01 至 2026-12-30")
      assert_response :success
      assert_select ".list-feedback, input[aria-invalid=true]", count: 0
    end
  end

  test "old operation links with only a start or end date still filter normally" do
    %i[from to].each do |key|
      get admins_operation_logs_path, params: { key => "2026-12-10" }
      assert_response :success
      assert_select "input#log-date-range[value=?]", key == :from ? "2026-12-10 – " : " – 2026-12-10"
    end
  end
end
