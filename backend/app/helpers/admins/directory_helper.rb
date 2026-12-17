module Admins::DirectoryHelper
  def area_coverage(area)
    return "独立开放" if area.enabled?
    covered = area.covered_by
    covered ? "随#{covered.fullname}覆盖" : "未覆盖"
  end

  def directory_history_link(kind, target = nil, label: nil)
    data = @context.except(:page).merge(target: target&.id, return_page: @context[:page])
    link_to admins_directory_history_path(kind, data), class: "btn btn-sm text-nowrap", aria: { label: label } do
      safe_join([ render("layouts/admins/icon", name: :history), "查看历史" ])
    end
  end

  def directory_value(key, value)
    return "—" if value.nil? || value == ""
    return value ? "是" : "否" if [ true, false ].include?(value)
    if key.in?(%w[area_id default_area_id])
      return [ @paths[value]&.full_path, "##{value}" ].compact.join(" ")
    end
    key == "deleted_at" ? admin_list_time(Time.zone.parse(value)) : value.to_s
  end
end
