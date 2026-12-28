require "test_helper"

class AdminListProgressTest < ActionView::TestCase
  def render_progress(*items)
    render partial: "admins/shared/list_progress", locals: { items: items }
  end

  test "zero, one and two items never add an empty or redundant disclosure" do
    render_progress
    assert_dom ".list-progress", text: "—"
    assert_dom "details", false
    render_progress({ label: "待回应" })
    assert_dom ".list-progress > div", text: "待回应"
    assert_dom "details", false
    render_progress({ label: "待回应", tone: "text-danger" }, { label: "加时 60 分钟" })
    assert_dom ".list-progress > div", count: 2
    assert_dom ".text-danger", text: "待回应"
    assert_dom "details", false
  end

  test "many items keep their original order, links, escaped text and the count of the remaining items" do
    render_progress({ label: "投诉待回应", tone: "text-danger" }, { label: "佣金待核对", url: "/authorized/detail" },
      { label: "加时 <60> 分钟" })
    assert_dom ".list-progress > div", count: 1, text: "投诉待回应"
    assert_dom "details:not([open]) summary", text: "另 2 项"
    assert_equal [ "投诉待回应", "佣金待核对", "加时 <60> 分钟" ], css_select("summary").sole["title"].lines.map(&:chomp)
    assert_dom "details a[href=?]", "/authorized/detail", text: "佣金待核对"
    assert_dom ".list-progress-details div:last-child", text: "加时 <60> 分钟"
  end
end
