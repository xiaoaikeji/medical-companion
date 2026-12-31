class AddMenuActionsToLinks < ActiveRecord::Migration[8.1]
  # "location" was already offered by the model but missing from the constraint.
  PREVIOUS_TYPES = %w[none page tab webview miniprogram contact location].freeze
  BUILTIN_TYPES = %w[bind_phone settings logout].freeze

  def up
    replace_type_constraint(PREVIOUS_TYPES + BUILTIN_TYPES)
    builtin = "link_type IN (#{quoted(BUILTIN_TYPES)})"
    add_index :links, %i[app_id link_type], unique: true,
      where: "app_id IS NOT NULL AND #{builtin}", name: "index_links_unique_app_builtin"
    add_index :links, :link_type, unique: true,
      where: "app_id IS NULL AND #{builtin}", name: "index_links_unique_shared_builtin"
  end

  # Keeps every row. Older code cannot display built-in rows, so an administrator must remove them first.
  # "location" stays allowed because the previous application code already offers it.
  def down
    if select_value("SELECT 1 FROM links WHERE link_type IN (#{quoted(BUILTIN_TYPES)}) LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "请先在页面配置中删除绑定手机号、账号设置、退出登录菜单项，再回退"
    end

    remove_index :links, name: "index_links_unique_shared_builtin"
    remove_index :links, name: "index_links_unique_app_builtin"
    replace_type_constraint(PREVIOUS_TYPES)
  end

  private

  def replace_type_constraint(types)
    remove_check_constraint :links, name: "links_type_valid"
    add_check_constraint :links, "link_type IN (#{quoted(types)})", name: "links_type_valid"
  end

  def quoted(values) = values.map { |value| connection.quote(value) }.join(", ")
end
