module Admins::OperationLogsHelper
  SERVICE_LOG_FIELDS = {
    "名称" => "name", "分类" => "category_id", "服务编号" => "code", "分钟" => "duration", "履约" => "enabled",
    "地点" => "location_type", "排序" => "sort", "售价（分）" => "price", "划线价（分）" => "original_price",
    "归档时间" => "deleted_at", "推荐" => "recommend", "内部备注" => "note", "技能和资质" => "requirements"
  }.freeze
  SERVICE_LOG_SECTIONS = {
    "介绍与须知" => {
      "服务介绍" => "details.intro", "服务步骤" => "details.steps", "费用包含" => "details.included",
      "费用不含" => "details.excluded", "预约须知" => "details.notice", "展示标签" => "details.tags",
      "首页位置" => "details.homepage.position"
    },
    "预约和权益条件" => {
      "已停售" => "rules.sale_closed", "无需额外技能" => "rules.no_skill_required", "本人到场" => "rules.requires_presence",
      "专项授权" => "rules.manual_approval_required", "需紧急联系人" => "rules.emergency_contact_required",
      "完单需反馈" => "rules.feedback_required", "至少提前（分钟）" => "rules.advance_booking",
      "所需资料" => "rules.required_documents", "加时单位（分钟）" => "rules.overtime.unit_minutes",
      "加时费（分）" => "rules.overtime.unit_cents", "允许积分抵扣" => "rules.points.redeem",
      "抵 1 元所需积分" => "rules.points.per_yuan", "单笔上限（%）" => "rules.points.cap", "实付每元赠分" => "rules.points.reward"
    }
  }.freeze

  # Old service rows omitted these defaults. Recording them explicitly does not change the booking requirements.
  OPTIONAL_RULE_DEFAULTS = {
    "rules.sale_closed" => false, "rules.manual_approval_required" => false,
    "rules.emergency_contact_required" => false, "rules.feedback_required" => false,
    "rules.advance_booking" => 0, "rules.required_documents" => []
  }.freeze

  # Restrict the comparison to fields exposed by the log projection. Never inspect live customer records.
  def service_log_comparison(log, fields)
    pairs = {}
    SERVICE_LOG_FIELDS.each { |label, key| pairs[label] = key if fields.key?(label) }
    SERVICE_LOG_SECTIONS.each { |label, keys| pairs.merge!(keys) if fields.key?(label) }
    changed, same = {}, {}
    pairs.each do |label, key|
      values = %w[before after].map do |side|
        key.split(".").reduce(log.details[side]) { |row, part| row[part] if row.is_a?(Hash) }
      end
      next if values.all?(&:nil?)

      if OPTIONAL_RULE_DEFAULTS.key?(key) && log.details.dig("before", "rules").is_a?(Hash)
        values.map! { |value| value.nil? ? OPTIONAL_RULE_DEFAULTS[key] : value }
      end
      display = values.map { |value| service_log_value(key, value) }
      if values.first == values.last
        same[label] = display.last
      else
        changed[label] = display
      end
    end
    [ changed, same, fields.except(*SERVICE_LOG_FIELDS.keys, *SERVICE_LOG_SECTIONS.keys) ]
  end

  private

  def service_log_value(key, value)
    return "是" if value == true
    return "否" if value == false
    return "—" if value.nil?
    return "未设置" if value.blank?
    if key == "requirements" && value.is_a?(Array)
      return value.map do |group|
        next "已隐藏" unless group.is_a?(Array) && group.all? { |id| id.is_a?(Integer) }
        codes = group.map { |id| "##{id}" }
        codes.one? ? codes.first : "（#{codes.join('、')}任选一项）"
      end.join(" 且 ")
    end
    if key == "rules.required_documents" && value.is_a?(Array)
      return value.map { |id| { 1 => "身份证", 2 => "医保卡" }.fetch(id, "其他资料") }.join("、")
    end
    return Service::LOCATIONS.fetch(value, "其他") if key == "location_type"
    return "已隐藏" unless value.is_a?(String) || value.is_a?(Numeric)

    value.to_s.gsub("[FILTERED]", "已隐藏")
  end
end
