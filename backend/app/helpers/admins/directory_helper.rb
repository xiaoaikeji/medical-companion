module Admins::DirectoryHelper
  def area_coverage(area)
    return "独立开放" if area.enabled?
    covered = area.covered_by
    covered ? "随#{covered.fullname}覆盖" : "未覆盖"
  end
end
