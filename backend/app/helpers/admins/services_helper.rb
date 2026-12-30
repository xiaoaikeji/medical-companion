module Admins::ServicesHelper
  def category_level_filters(tree, selected, label: "服务分类")
    active = tree.rows.select(&:active?)
    children = active.group_by(&:parent_id)
    path = active.any? { |row| row.id == selected } ? tree.ancestors(selected).map(&:id) : []

    [ nil, *path ].each_with_index.filter_map do |parent_id, depth|
      siblings = children[parent_id]
      next unless siblings

      level = "一二三四五六七八九十"[depth] || depth + 1
      title = depth.zero? ? label : "#{level}级分类"
      choices = siblings.map { |row| [ row.name, row.id ] }
      admin_category_filter(title, choices, path[depth] || parent_id).merge(all_value: parent_id, pill_limit: 20)
    end
  end

  def service_cover(service)
    { asset: image_admins_service_path(service), title: "项目封面" } if service.image.attached?
  end

  def service_requirements(service, skills)
    return @input[:requirements].to_h.values if @input

    by_id = skills.index_by(&:id)
    rows = []
    ServiceSkill.groups(service).each do |ids|
      sides = ids.group_by { |id| by_id.fetch(id).kind.to_s }
      if sides.size == 2
        rows << sides.merge("either" => "1")
      elsif rows.last && rows.last.size == 1 && (rows.last.keys & sides.keys).empty?
        rows.last.merge!(sides)
      else
        rows << sides
      end
    end
    rows.presence || [ {} ]
  end
end
