class TakerEligibility
  def initialize(taker, items:, account:, at: Time.current)
    @taker, @account, @at = taker, account, at
    @effective = items.select { |item| item.effective_at?(at) }.index_by(&:skill_id)
  end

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
      issues << "本人不能承接自己下的订单"
    end
    issues
  end

  def restrictions(service, groups:, selected: [], finish: @at, accepted: false)
    valid = @effective.filter_map { |id, item| id if !item.expires_at || item.expires_at >= finish }
    self.class.conditions(service, groups, selected, valid,
      approved: @taker.approved?(service.id), blocked: @taker.blocked?(service.id),
      excluded: !accepted && @taker.excluded?(service.id))
  end

  def self.conditions(service, groups, selected, valid, approved:, blocked:, excluded:)
    result = []
    result << "平台已限制" if blocked
    result << "本人已关闭" if excluded
    result << "缺少专项授权" if service.rules["manual_approval_required"] && !approved
    result << "未设置能力要求" if groups.empty? && service.rules["no_skill_required"] != true
    groups.each_with_index do |ids, index|
      result << "第#{index + 1}组能力条件未满足" unless ids.intersect?(valid)
    end
    result << "未满足指定能力" unless (selected - valid).empty?
    result
  end
end
