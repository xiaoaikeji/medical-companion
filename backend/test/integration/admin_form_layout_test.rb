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
    [ admins_point_settings_path, admins_membership_settings_path, new_admins_user_point_path(@user),
      new_admins_administrator_path, new_admins_app_path, new_admins_category_path(kind: "product"),
      new_admins_membership_level_path, new_admins_offer_path("coupon"), new_admins_offer_path("plan") ].each do |path|
      get path
      assert_response :ok
      assert_select ".btn-list.justify-content-center.column-gap-4.row-gap-3 button[data-admin-submit]", count: 1
    end
  end

  test "adding an exchange group keeps the draft without saving the plan" do
    row = offer("plan")
    original = row.attributes
    patch admins_offer_path("plan", row), params: { offer: plan_fields.merge(name: "未保存的套餐"), add_group: "1" }
    assert_response :ok
    assert_select "#offer_name[value='未保存的套餐']"
    assert_select "#offer_gift[checked]"
    assert_select "#group-0[value='任选']"
    assert_select "#units-0[value='2']"
    assert_select "#group-2"
    assert_equal original, row.reload.attributes
  end

  test "new and existing offers use the same grouped fields" do
    %w[coupon plan].each do |kind|
      row = offer(kind)
      [ new_admins_offer_path(kind), edit_admins_offer_path(kind, row) ].each do |path|
        get path
        assert_response :ok
        assert_select "form[data-admin-form]", count: 1 do
          assert_select "> section.card", minimum: 2
          assert_select "> .card .card-footer button[type=submit]", minimum: 1
        end
        assert_select "form > section.card > .card-header #offer_enabled", count: 0
        assert_select "form > section.card > .card-body #offer_enabled[role=radiogroup] input[type=radio]", count: 2
        assert_select "#offer_enabled input[checked]", count: 1
        assert_select "form > section.card > .card-header h2", text: "使用规则"
        toggle = kind == "plan" ? "#offer_gift" : "#offer_points"
        assert_select ".card-header #{toggle}", count: 0
        if kind == "plan"
          assert_select "button[aria-label=查看兑换分组说明][title*='共用 3 次'][title*='另算 2 次'][title*='保存'] + button[name=add_group]"
        end
        assert_select ".card-header:has(h2:contains('使用规则')) + .card-body" do
          if kind == "plan"
            assert_select "input#offer_gift[type=checkbox]"
          else
            assert_select "#offer_points[role=radiogroup] input[type=radio]", count: 2
            assert_select "#offer_points input[checked]", count: 1
          end
        end
        assert_select "form > section.card .col-12.col-md-6 #offer_name"
        assert_select "form > section.card .col-12.col-md-6 .input-group #offer_stock"
        assert_select "form > section.card .col-12.col-md-6 .input-group #offer_per_user"
        assert_select ".card-header button[name=add_group]", count: kind == "plan" ? 1 : 0
        assert_select ".card-footer a.btn", text: "取消"
        assert_select ".card-footer button[type=submit]", text: "保存"
      end
    end
  end
end
