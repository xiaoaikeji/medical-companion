# The confirmation must describe the same evidence the administrator saw.
# Use only a digest in the signed form, never personal details or attachment IDs.
class TakerReview
  attr_reader :account, :items, :areas, :projects, :skills, :groups, :previous, :at

  def initialize(taker, access, lock: false)
    @taker = taker
    if lock
      Category.synchronize!(shared: true)
      Area.connection.execute("LOCK TABLE areas IN SHARE MODE")
    end
    @account = account_for(access, lock) if taker.user_id
    @areas = Area.where(id: taker.area_ids + [ taker.area_id ]).preload(parent: :parent).index_by(&:id)
    @items = taker.taker_skills.order(:id).preload(:proofs_attachments).to_a
    @previous = taker.suspended_from if taker.status == 3
    @projects = []
    @groups = {}
    load_projects if @previous
    @skills = Skill.where(id: @items.map(&:skill_id) + @groups.values.flatten).order(:id).index_by(&:id)
    @items.each { |item| item.skill = @skills.fetch(item.skill_id) }
    @at = Time.current
  end

  def transitions
    case @taker.status
    when 0
      actions = { "decline" => 2 }
      actions["admit"] = 4 if effective_ids.any?
      actions
    when 2 then { "reapply" => 0 }
    when 1, 4 then { "suspend" => 3 }
    when 3 then @previous ? { "restore" => @previous } : {}
    else {}
    end
  end

  def fingerprint
    location = @areas.values.flat_map(&:lineage).uniq.sort_by(&:id)
    Digest::SHA256.hexdigest([
      @taker.attributes.except("updated_at", "created_at"), @previous,
      @account && [ @account.id, @account.status, @account.updated_at.iso8601(6) ],
      location.map { |area| [ area.id, area.parent_id, area.updated_at.iso8601(6) ] },
      @items.map { |item| [ item.id, item.updated_at.iso8601(6), item.status, item.effective_at?(@at), item.expires_at, item.details ] },
      @items.flat_map(&:proofs_attachments).sort_by(&:id).map { |file| [ file.id, file.record_id, file.blob_id ] },
      @skills.values.map { |skill| [ skill.id, skill.revision, skill.enabled?, skill.rules ] },
      @projects.map { |service| [ service.id, service.lock_version, @groups[service.id] ] }
    ].to_json)
  end

  def restrictions(service)
    result = []
    result << "平台已限制" if Array(@taker.audit["blocked_service_ids"]).include?(service.id)
    result << "本人已关闭" if Array(@taker.profile.dig("preferences", "excluded_service_ids")).include?(service.id)
    if service.rules["manual_approval_required"] && !Array(@taker.audit["approved_service_ids"]).include?(service.id)
      result << "缺少专项授权"
    end
    unless service.rules["no_skill_required"]
      groups = @groups.fetch(service.id, [])
      result << "能力条件未满足" if groups.empty? || groups.any? { |group| !group.intersect?(effective_ids) }
    end
    result
  end

  def effective_ids
    @effective_ids ||= items.select { |item| item.effective_at?(@at) }.map(&:skill_id)
  end

  private

  def account_for(access, lock)
    accounts = access.users.select(:id, :nickname, :platform, :user_no, :status, :updated_at)
    accounts = accounts.lock("FOR SHARE") if lock
    accounts.find_by(id: @taker.user_id)
  end

  def load_projects
    @projects = Service.where(deleted_at: nil).select(:id, :name, :enabled, :deleted_at, :rules, :lock_version).order(:sort, :id).to_a
    @groups = ServiceSkill.where(service_id: @projects.map(&:id)).order(:group_no, :skill_id)
      .group_by(&:service_id).transform_values { |rows| rows.group_by(&:group_no).values.map { |group| group.map(&:skill_id) } }
  end
end
