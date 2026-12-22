class ServiceSkill < ApplicationRecord
  belongs_to :service
  belongs_to :skill
  validates :group_no, numericality: { only_integer: true, greater_than: 0 }

  def self.groups(service)
    service.service_skills.order(:group_no, :skill_id).group_by(&:group_no).values.map { |rows| rows.map(&:skill_id) }
  end

  def self.parse(input, prior: [])
    rows = input || {}
    raise Catalog::Error, "请重新选择所需技能和资质" unless rows.is_a?(Hash)

    groups = rows.values.flat_map do |row|
      raise Catalog::Error, "请核对技能条件" unless row.is_a?(Hash)
      sets = Skill::KINDS.keys.map do |kind|
        raw = Array(row[kind.to_s]).compact_blank
        ids = raw.map { |value| Directory.id(value) }.uniq
        unless ids.empty? || (ids.none?(&:nil?) && Skill.where(kind: kind, id: ids).where("enabled OR id IN (?)", prior.flatten).order(:id).lock("FOR SHARE").pluck(:id) == ids.sort)
          raise Catalog::Error, "技能或资质已停用或类型有误，请重新选择"
        end
        ids.sort
      end.reject(&:empty?)
      row["either"] == "1" && sets.any? ? [ sets.flatten.sort ] : sets
    end.uniq
    disabled = Skill.where(enabled: false, id: groups.flatten).pluck(:id)
    if (groups - prior).any? { |group| group.intersect?(disabled) }
      raise Catalog::Error, "新条件请使用已启用的技能或资质"
    end
    groups
  end

  def self.replace!(record, groups)
    return if groups == self.groups(record)

    where(service: record).delete_all
    record.service_skills.reset
    groups.each_with_index do |ids, index|
      ids.each { |id| record.service_skills.create!(skill_id: id, group_no: index + 1) }
    end
  end
end
