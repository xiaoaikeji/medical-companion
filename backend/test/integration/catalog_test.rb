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
