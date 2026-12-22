require "test_helper"
require_relative "../support/marketing_setup"

class AdminFormLayoutTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include MarketingSetup

  setup do
    setup_marketing("product")
    sign_in @actor
  end

  teardown { restore_marketing }

  test "one or more form actions use the same centered Tabler gaps" do
    [ admins_point_settings_path, new_admins_user_point_path(@user),
      new_admins_administrator_path, new_admins_app_path, new_admins_category_path(kind: "product"),
      new_admins_membership_level_path, new_admins_offer_path("coupon"), new_admins_offer_path("plan") ].each do |path|
      get path
      assert_response :ok
      assert_select ".btn-list.justify-content-center.column-gap-4.row-gap-3 button[data-admin-submit]", count: 1
    end
  end

  test "new and existing offers use the same grouped fields" do
    %w[coupon plan].each do |kind|
      row = offer(kind)
      [ new_admins_offer_path(kind), edit_admins_offer_path(kind, row) ].each do |path|
        get path
        assert_response :ok
        assert_select "form.card > .card-header #offer_enabled", count: 0
        assert_select "form.card > .card-body #offer_enabled[role=switch]"
        assert_select "form.card > .card-header h2", text: "使用规则"
        assert_select "form.card .col-12.col-md-6 #offer_name"
        assert_select "form.card .col-12.col-md-6 .input-group #offer_stock"
        assert_select "form.card .col-12.col-md-6 .input-group #offer_per_user"
        assert_select ".card-header button[name=add_group]", count: kind == "plan" ? 1 : 0
        assert_select ".card-footer a.btn", text: "取消"
        assert_select ".card-footer button[type=submit]", text: "保存"
      end
    end
  end
end
