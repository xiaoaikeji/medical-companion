require "test_helper"
require_relative "../support/marketing_setup"

class AdminListFiltersTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include MarketingSetup

  setup do
    setup_marketing("product")
    sign_in @actor
    App.create!(provider: "wechat", app_type: "official_account", appid: "filters", nickname: "测试公众号", status: "disabled")
  end

  teardown { restore_marketing }

  test "sidebar lists share keyword, date and action controls and reset to their default URLs" do
    dated = [ admins_payment_records_path, admins_refund_records_path, admins_point_flows_path, admins_system_logs_path ]
    paths = dated + [
      admins_users_path, admins_apps_path, admins_channel_qrcodes_path, admins_administrators_path, admins_areas_path, admins_hospitals_path,
      admins_categories_path, admins_point_accounts_path, admins_membership_levels_path, admins_membership_roster_path,
      admins_offers_path("coupon"), admins_benefits_path("coupon"), admins_offers_path("plan"), admins_benefits_path("plan")
    ]
    paths.each do |path|
      get path
      assert_response :success
      assert_select "form.list-search .list-search-actions a", count: 0
      filters = {}
      filters[:q] = "test" unless path == admins_system_logs_path
      filters[:date_range] = "2026-12-01 – 2026-12-31" if dated.include?(path)
      get path, params: filters
      assert_response :success
      assert_select ".card-header > form.list-search.d-flex.flex-wrap.w-100[role=search]", count: 1 do
        assert_select ".list-keyword > input[type=search][name=q]:not([size])", count: filters.key?(:q) ? 1 : 0
        assert_select ".list-date > .input-group > label + input[name=date_range]", count: dated.include?(path) ? 1 : 0
        assert_select ".list-search-actions button[type=submit]", text: "搜索"
        assert_select ".list-search-actions a[href=?]", path, text: "重置筛选"
        assert_select ".list-search-actions a svg", count: 1
        assert_select ".list-keyword.col-sm-2, .list-date.col-sm-3", count: 0
      end
    end
  end

  test "short and named options use responsive columns while the audit log retains its grid" do
    [ admins_point_flows_path, admins_benefits_path("coupon"), admins_benefits_path("plan") ].each do |path|
      get path
      assert_select ".list-search .col-sm-3.col-xl-2 > select[data-enhanced-select]"
      assert_select ".list-search .col-sm-4.col-xl-2 > select[name=app_id]"
    end
    get admins_membership_roster_path
    assert_select ".list-search .col-sm-4.col-xl-2 > select[name=level]"
    get admins_operation_logs_path, params: { status: "success" }
    assert_select "form.list-search", count: 0
    assert_select "form.row .col-xl-3 .list-date"
    assert_select "form.row a[href=?]", admins_operation_logs_path, text: "重置筛选"
  end

  test "reset keeps personal benefit scope and clears nondefault page link selections" do
    get admins_benefits_path("coupon", owner: @user.id, q: "test", back: { page: 2 })
    assert_select ".list-search-actions a[href=?]", admins_benefits_path("coupon", owner: @user.id, back: { page: 2 }), text: "重置筛选"

    get admins_page_links_path
    assert_select "a", text: "重置筛选", count: 0
    [ { position: "profile_menu" }, { app_id: @origin_app.id } ].each do |filters|
      get admins_page_links_path, params: filters
      assert_select "a[href=?]", admins_page_links_path, text: "重置筛选"
    end
  end
end
