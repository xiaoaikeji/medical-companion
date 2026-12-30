require "test_helper"
require_relative "../support/example_catalog"
require_relative "../support/membership_policies"

class CatalogTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @prior = [ Catalog.policy, Catalog.source, Memberships.policy ]
    @actor = create_authorized_admin!(role: "super_admin", username: "designer")
    sign_in @actor
    Catalog.policy = ExampleCatalog
    @root = Category.create!(name: "日常", kind: "product")
    @child = Category.create!(name: "清洁", kind: "product", parent: @root)
    @other = Category.create!(name: "清洁", kind: "service")
  end

  teardown { Catalog.policy, Catalog.source, Memberships.policy = @prior }

  test "category lists fill only the empty state and reset cancelled archive drafts" do
    get admins_categories_path(kind: "plan")
    assert_select "main .container-xl.flex-fill section.card.flex-fill .empty-title", text: "暂无套餐分类"
    assert_select "form.list-search input[name=q]"
    assert_select "table, .pagination", count: 0
    assert_select ".list-search-actions a", count: 0
    get admins_categories_path(kind: "plan", state: "disabled")
    assert_select ".list-search-actions a[href=?]", admins_categories_path(kind: "plan"), text: "重置筛选"

    get admins_categories_path(kind: "service", state: "disabled")
    assert_select "section.card.flex-fill .empty-title", text: "暂无符合条件的分类"
    get admins_categories_path(kind: "product", q: "未开设")
    assert_select "section.card.flex-fill .empty-title", text: "暂无符合条件的分类"

    @child.update!(state: "archived")
    get admins_categories_path(kind: "product")
    assert_select "section.card.flex-fill, .empty", count: 0
    assert_select "tbody td.list-name-wide [data-list-text].text-truncate-2", count: 2
    assert_select ".modal[data-action-dialog] form input[name='category[archive_reason]'][required]", count: 2
    assert_select "#category-archive-#{@child.id} input[name='category[state]'][value=disabled]"
  end

  test "category editor omits the entire branch and keeps the original parent on an invalid move" do
    grandchild = Category.create!(kind: "product", parent: @child, name: "上门清洁")
    sibling = Category.create!(kind: "product", parent: @root, name: "收纳")
    Category.create!(kind: "product", name: "保洁", state: "disabled")
    parent_ids = -> { css_select("#category_parent_id option").filter_map { |option| option["value"].presence&.to_i } }

    get new_admins_category_path(kind: "product")
    assert_equal [ @root.id, @child.id, grandchild.id, sibling.id ], parent_ids.call
    get edit_admins_category_path(@root)
    assert_empty parent_ids.call
    get edit_admins_category_path(@child)
    assert_equal [ @root.id, sibling.id ], parent_ids.call

    patch admins_category_path(@child), params: { category: { parent_id: grandchild.id, lock_version: @child.lock_version, note: "保留修改" } }
    assert_response :unprocessable_content
    assert_select ".alert", text: /上级分类.*不能选择自身或下级/
    assert_select "#category_parent_id option[selected][value=?]", @root.id.to_s
    assert_select "#category_note[value=?]", "保留修改"
    assert_equal [ @root.id, sibling.id ], parent_ids.call
    assert_equal @root.id, @child.reload.parent_id
  end

  test "category validation reports Chinese names and inclusive sort bounds without losing input" do
    [ -2_147_483_649, 2_147_483_648 ].each do |value|
      post admins_categories_path(kind: "plan"), params: { category: { name: " ", sort_order: value, lock_version: "0", note: "核对价格" } }
      assert_response :unprocessable_content
      assert_select ".alert", text: /分类名称不能为空.*排序必须是 -2147483648 至 2147483647 之间的整数/
      assert_select "#sort_order-error", text: "必须是 -2147483648 至 2147483647 之间的整数"
      assert_select "#category_sort_order[value=?]", value.to_s
      assert_select "#category_note[value=?]", "核对价格"
    end
    [ -2_147_483_648, 2_147_483_647 ].each do |value|
      assert Category.new(kind: "plan", name: "随访", sort_order: value).valid?
    end
  end

  test "category scopes, upload, impacts, restore and stale or unauthorized posts" do
    refute @root.update(parent_id: @child.id)
    refute @child.update(parent_id: @other.id)
    refute @child.reload.update(parent_id: @child.id)
    refute @root.reload.update(state: "archived")
    assert_equal [ @child ], Catalog.tree("product").descendants(@root.id)
    get admins_categories_path(kind: "product", q: "日常")
    assert_select "tbody tr", count: 2
    assert_select "td", text: /日常 \/ 清洁/
    input = { name: "新版", state: "archived", reason: "换季", lock_version: "0", position: "首页", sort_order: "3" }
    patch admins_category_path(@child), params: { category: input.merge(image: file_fixture_upload("storage.png", "image/png")) }
    assert_response :see_other
    assert_equal "archived", @child.reload.state
    get image_admins_category_path(@child)
    assert_response :ok
    get admins_operation_log_path(Log.find_by!(action: "category.save"))
    assert_response :ok
    assert_includes response.body, "换季"
    patch admins_category_path(@child), params: { category: input.merge(state: "active") }
    assert_response :unprocessable_content
    patch admins_category_path(@child), params: { category: input.merge(state: "active", lock_version: @child.reload.lock_version.to_s) }
    assert_response :unprocessable_content
    patch admins_category_path(@child), params: { category: input.merge(state: "disabled", lock_version: @child.reload.lock_version.to_s) }
    assert_response :see_other
    patch status_admins_category_path(@child), params: { category: { state: "active", lock_version: @child.reload.lock_version.to_s } }
    assert_response :see_other
    assert @child.reload.active?
    create_authorized_admin!(username: "backup", role: "super_admin")
    @actor.update!(role: "operator")
    patch admins_category_path(@child), params: { category: input.merge(lock_version: "2") }
    assert_response :forbidden
    get admins_categories_path
    assert_response :forbidden
    Catalog.policy = nil
    get admins_categories_path
    assert_response :not_found
    assert @child.reload.active?
  end

  [ "product", "service" ].each do |kind|
    test "#{kind} catalog selection, exclusion, scope and legacy protection" do
      Memberships.policy = kind == "product" ? ShopMembership : HomeMembership
      node = kind == "product" ? @child : @other
      item = Catalog::Item.new("A", "同名", node.id, true)
      Catalog.source = ExampleCatalog::Source.new(kind, [ item, item, item.with(id: "B"), item.with(id: "C"), item.with(id: "D", active: false) ])
      opts = Catalog.options(admin: @actor)
      assert_equal %w[A B C], opts.search(query: "同名", category_id: node.parent_id || node.id).map(&:id)
      assert_equal [ 5, false, 0 ], %w[A B C].map { |id| Catalog.points_rule(5, { "B" => false, "C" => 0 }, id) }
      assert_raises(Catalog::Error) { opts.verify!(%w[D]) }
      refute node.update(state: "disabled")
      get new_admins_membership_level_path
      assert_select "[data-catalog] input[type=checkbox]", count: 3
      assert_select "#level_services", count: 0
      fields = { version: "0", name: "示例", rank: "1", count: "1", amount: "1", minimum: "5", discount: "1",
        enabled: "1", auto: "1", coverage: "selected", reason: "试运行" }
      data = { level: fields, chosen: %w[A B], exceptions: { A: { mode: "inherit" }, B: { mode: "off" },
        C: { mode: "custom", minimum: "8", discount: "2" } } }
      post admins_membership_levels_path, params: data.merge(level: fields.merge(rank: ""))
      assert_response :unprocessable_content
      assert_select "select[name='exceptions[B][mode]'] option[selected][value=off]"
      post admins_membership_levels_path, params: data.merge(chosen: [])
      assert_response :unprocessable_content
      post admins_membership_levels_path, params: data.merge(chosen: %w[D])
      assert_response :unprocessable_content
      post admins_membership_levels_path, params: data
      assert_response :see_other
      rules = Memberships::Rules.current
      code = rules.levels.sole["code"]
      assert_equal [ 100, 0, 200, 0 ], %w[A B C D].map { |id| rules.benefit(code, id, 1000) }
      get edit_admins_membership_level_path(1)
      assert_select "[data-catalog] input[checked]", count: 2
      Catalog.source.rows = [ item ]
      patch admins_membership_level_path(1), params: { level: fields.except(:enabled).merge(version: "1", coverage: "all"),
        exceptions: { A: { mode: "inherit" } } }
      assert_response :unprocessable_content
      assert_equal %w[A B], Memberships::Rules.current.levels.sole["services"]
      Catalog.source.rows = [ item.with(category_id: nil) ]
      assert_raises(Catalog::Error) { Catalog.options(admin: @actor) }
      Catalog.source = nil
      get edit_admins_membership_level_path(1)
      assert_select "#level_services[value='A B']"
    end
  end
end
