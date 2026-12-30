module Admins::TakersHelper
  DECISION_BUTTONS = {
    "admit" => [ "通过入驻", :check ], "decline" => [ "驳回入驻", :close ],
    "reapply" => [ "重新提交", :send ], "suspend" => [ "停用人员", :close ], "restore" => [ "恢复人员", :rotate ]
  }.freeze

  # Only summarize already visible work in the person detail.
  def taker_pending_tasks
    tasks = []
    if @taker.status == 0
      tasks << [ "入驻审核", "待审核", "核对档案、服务范围及有效能力", "#admission", "核对" ]
    elsif @taker.status.in?([ 1, 4 ]) && !@taker.user_id
      tasks << [ "账号绑定", "待绑定", "入驻已通过，尚未绑定本人账号", account_admins_taker_path(@taker, @context), "绑定" ]
    end
    @items.each do |item|
      next unless item.reviewable?
      label = item.skill.kind == 1 ? "技能认定" : "资质认定"
      result = item.renewal_result || item.result
      tasks << [ label, result, item.skill.name, qualification_admins_taker_path(@taker, @context.merge(skill_id: item.skill_id)), "审核" ]
    end
    tasks
  end

  def personnel_notice
    case @taker.status
    when 0
      return "尚无有效技能或资质，请先完成至少一项认定，再通过入驻。" if @review.effective_ids.empty?
      "请核对本人身份、服务地区和已认定的能力。"
    when 2
      "请按驳回原因补正原档案，保存后在此重新提交。"
    when 3
      return "查不到可靠的停用前状态，请先核实历史记录。当前不能恢复。" unless @review.previous
      "恢复前请复核资质有效期和项目要求。恢复后为#{Taker::STATUSES.fetch(@review.previous)}。"
    when 4
      "休息期间不接新单，已接订单仍按原约定履行。"
    when 1
      "接新单还需满足项目要求、服务范围和排班等条件。"
    end
  end

  def decision_impact(action, status)
    case action
    when "admit"
      "通过后为休息中，由本人开启接单。未绑定本人账号或账号停用时，无法进入工作台或接单。"
    when "decline"
      "请写清需要补正的内容。驳回后可在原档案修改并重新提交，已认定的单项能力保留。"
    when "reapply"
      "原档案将回到待审核，保留账号绑定和单项认定结果。"
    when "suspend"
      "立即停止接派新单，禁止进入工作台和查看客户资料。已接订单需另行核对交接，不会自动取消。用户账号和已有权益不变。"
    when "restore"
      "恢复为#{Taker::STATUSES.fetch(status)}。账号状态、个人偏好和项目限制不变。过期证明仍不能使用。"
    end
  end

  def admission_time
    value = @taker.audit["reviewed_at"]
    admin_list_time(Time.iso8601(value).in_time_zone) if value.is_a?(String)
  rescue ArgumentError
    nil
  end

  def project_match(reasons)
    label, tone, details = if reasons.empty?
      [ "具备条件", "success", [] ]
    elsif reasons.include?("平台已限制")
      [ "平台限制", "danger", reasons - [ "平台已限制" ] ]
    elsif reasons.include?("本人已关闭")
      [ "本人关闭", "secondary", reasons - [ "本人已关闭" ] ]
    elsif reasons == [ "缺少专项授权" ]
      [ "待授权", "warning", [ "需平台单独确认" ] ]
    else
      [ "不满足", "danger", reasons ]
    end
    [ tag.span(label, class: "badge bg-#{tone}-lt"), details.join("、") ]
  end

  def project_requirements(service)
    groups = @review.groups.fetch(service.id, [])
    rules = groups.map do |ids|
      ids.map { |id| @review.skills[id].name + (@review.skills[id].enabled? ? "" : "（已停用）") }.join("或")
    end
    rules << "无需额外技能" if service.rules["no_skill_required"]
    rules << (@taker.approved?(service.id) ? "已专项授权" : "需平台单独授权") if service.rules["manual_approval_required"]
    rules.join("，并且").presence || "未设置能力要求"
  end

  def weekly_summary(weekly)
    weekly.sort.slice_when { |(day, slots), (other, following)| other.to_i != day.to_i + 1 || slots != following }.map do |group|
      first, last = group.first.first, group.last.first
      label = [ first, last ].uniq.map { |key| TakerSchedule::DAYS[key.to_i - 1] }.join("至")
      [ label, first, group.first.last ]
    end
  end

  # Tabler stars; a partial star clips a filled copy across the glyph (x 2–22 of 24).
  def taker_rating_stars(value, label: nil)
    stars = (0..4).map do |index|
      part = (value - index).clamp(0, 1)
      filled = render("layouts/admins/icon", name: :star, icon_class: "icon-filled")
      next filled if part >= 1

      empty = render("layouts/admins/icon", name: :star, icon_class: "text-secondary")
      next empty if part <= 0

      right = (100 - (2 + 20 * part) * 100 / 24.0).round(2)
      overlay = tag.span(filled, class: "position-absolute top-0 start-0 d-inline-flex", style: "clip-path: inset(0 #{right}% 0 0)")
      tag.span(safe_join([ empty, overlay ]), class: "position-relative d-inline-flex")
    end
    tag.span(safe_join(stars), class: "d-inline-flex", style: "color: var(--tblr-yellow)", role: ("img" if label), aria: { label: label, hidden: (true unless label) })
  end

  def taker_badge(record)
    tone = %w[warning success danger secondary info].fetch(record.status)
    tag.span(record.status_label, class: "badge bg-#{tone}-lt")
  end

  def qualification_badges(item)
    safe_join([ item.result, item.renewal_result ].compact.map { |result| qualification_status_badge(result) })
  end

  def qualification_event(event)
    name = event["renewal"] ? "续证" : "登记"
    case event["status"]
    when 0 then [ event["renewal"] ? "提交续证" : "提交登记", :send, "blue" ]
    when 1 then [ name + (event["reviewer_id"] ? "审核通过" : "免审通过"), :check, "green" ]
    when 2 then [ "#{name}已驳回", :close, "red" ]
    else [ "已停用", :history, "secondary" ]
    end
  end

  def qualification_status_badge(result)
    tone = case result
    when "审核通过", "免审通过" then "success"
    when "待审核", "待补核", "续证待审核", "待绑定" then "warning"
    when "已驳回", "已到期", "续证已驳回" then "danger"
    else "secondary"
    end
    tag.span(result, class: "badge bg-#{tone}-lt")
  end

  def taker_phone(record)
    number = record.phone
    number.length > 7 ? "#{number.first(3)}****#{number.last(4)}" : "****"
  end

  def taker_label(form, field, required: false, help: nil)
    text = TakerChange::FIELDS.fetch(field.to_s)
    tag.div(class: "d-flex align-items-center gap-1 mb-2") do
      safe_join([ form.label(field, text, class: class_names("form-label mb-0", required: required)),
        (render("admins/shared/field_help", text: help, label: "查看#{text}说明") if help) ])
    end
  end
end
