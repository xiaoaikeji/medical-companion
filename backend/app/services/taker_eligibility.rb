class TakerEligibility
  def initialize(taker, items:, account:, at: Time.current)
    @taker, @account, @at = taker, account, at
    @items = items.index_by(&:skill_id)
    @effective = @items.select { |_, item| item.effective_at?(at) }
  end

  def effective_ids = @effective.keys

  def identity_issues(buyer_id: nil, accepted: false)
    issues = []
    issues << "人员档案已删除" if @taker.deleted_at
    issues << "未通过入驻审核" if @taker.status.in?([ 0, 2 ])
    issues << "人员已停用" if @taker.status == 3
    issues << "本人休息中" if !accepted && @taker.status == 4
    if !@taker.user_id
      issues << "未绑定本人账号"
    elsif @account&.id != @taker.user_id || @account.status != "active"
      issues << "本人账号不可用"
    elsif buyer_id && @taker.user_id == Directory.id(buyer_id)
      issues << "下单用户与服务人员是同一人，无法接单。"
    end
    issues
  end

  def restrictions(service, groups:, selected: [], finish: @at, accepted: false, skills: nil)
    valid = @effective.filter_map { |id, item| id if !item.expires_at || item.expires_at >= finish }
    self.class.conditions(service, groups, selected, valid,
      approved: @taker.approved?(service.id), blocked: @taker.blocked?(service.id),
      excluded: !accepted && @taker.excluded?(service.id)) do |ids|
      if ids.any? { |id| @effective.key?(id) }
        "技能或资质有效期不能覆盖全程"
      else
        missing_skills(ids, skills)
      end
    end
  end

  def self.conditions(service, groups, selected, valid, approved:, blocked:, excluded:)
    result = []
    result << "平台已限制" if blocked
    result << "本人已关闭" if excluded
    result << "缺少专项授权" if service.rules["manual_approval_required"] && !approved
    result << "未设置能力要求" if groups.empty? && service.rules["no_skill_required"] != true
    groups.each_with_index do |ids, index|
      next if ids.intersect?(valid)
      result << (block_given? ? yield(ids) : "第#{index + 1}组能力条件未满足")
    end
    result << "未满足指定能力" unless (selected - valid).empty?
    result
  end

  private

  def missing_skills(ids, skills)
    skills ||= Skill.where(id: ids).index_by(&:id)
    names = ids.filter_map { |id| skills[id]&.name if skills[id]&.enabled? }
    return "所需技能或资质已停用" if names.empty?
    return "需具备#{names.join("或")}" if names.size > 1

    item = @items[ids.find { |id| skills[id]&.enabled? }]
    item ? "#{names.first}（#{item.result}）" : "缺少#{names.first}"
  end
end
