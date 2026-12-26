module Admins::ServicesHelper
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
