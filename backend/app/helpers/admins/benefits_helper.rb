module Admins::BenefitsHelper
  STATES = { "used" => "已使用", "held" => "已冻结", "expired" => "已过期", "available" => "可用",
    "future" => "未生效", "replaced" => "已补券", "paid" => "已付款", "closed" => "已关闭", "reserved" => "待付款",
    "active" => "使用中", "inactive" => "待激活", "gifting" => "转赠中", "refunded" => "已作废", "reviewing" => "售后待审核", "exhausted" => "已用完",
    "confirmed" => "已确认", "returned" => "已退次", "failed" => "退款失败" }.freeze
  SOURCES = { "admin" => "后台发放", "claim" => "主动领取", "newcomer" => "新人领券", "replacement" => "售后补券" }.freeze
  EVENTS = { "replace" => "补券", "return" => "返券", "reserve" => "提交购卡订单", "gift" => "发起转赠",
    "withdraw" => "撤回转赠", "receive" => "接收转赠", "extend" => "延期", "return_use" => "退次",
    "complete" => "服务完成", "request_refund" => "申请退款" }.freeze
  # Badge colours. Anything not listed is a finished or neutral state and stays grey.
  STATE_TONES = { "available" => "success", "active" => "success", "paid" => "success", "future" => "azure", "inactive" => "azure",
    "held" => "warning", "reserved" => "warning", "gifting" => "warning", "reviewing" => "warning", "used" => "blue",
    "exhausted" => "blue", "replaced" => "purple" }.freeze
  SOURCE_TONES = { "admin" => "azure", "claim" => "blue", "newcomer" => "teal", "replacement" => "purple" }.freeze
  ENTRY_TONES = { "已预约" => "warning", "退款处理中" => "warning", "售后锁定" => "warning", "退次待审核" => "warning",
    "已核销" => "success", "已退次" => "azure", "已退款" => "blue", "退款失败" => "danger" }.freeze
  REFUND_TONES = { "requested" => "warning", "unknown" => "warning", "approved" => "azure", "processing" => "azure",
    "succeeded" => "success", "failed" => "danger" }.freeze

  def benefit_app(app)
    name = app.nickname.presence || "应用 ##{app.id}"
    @app_counts[name].to_i > 1 ? "#{name} · ##{app.id}" : name
  end

  def benefit_order_visible?(record)
    @people.key?(record.user_id) && (!record.app_id || @apps.key?(record.app_id))
  end

  def benefit_person(id)
    user = @people[id]
    user ? "#{user.display_name} · #{user.user_no}" : "授权范围外"
  end

  def benefit_origin(app)
    return "—" unless app
    admin_app_origin(benefit_app(app), app.appid)
  end

  def benefit_badge(row)
    state = @coupon ? row.status : row.pass_card&.status || row.state
    benefit_tag STATES.fetch(state), STATE_TONES.fetch(state, "secondary")
  end

  def benefit_tag(text, tone)
    tag.span text, class: "badge bg-#{tone}-lt"
  end

  def benefit_source_badge(source)
    benefit_tag SOURCES.fetch(source), SOURCE_TONES.fetch(source)
  end

  def benefit_entry_badge(label)
    benefit_tag label, ENTRY_TONES.fetch(label, "secondary")
  end

  # Link only an order in scope that belongs to this owner and actually used this coupon.
  def benefit_coupon_orders
    @benefit_coupon_orders ||= if user_access.coordinate_orders? && benefit_order_visible?(@record)
      numbers = @events.filter_map { |event| benefit_event_order(event) } | [ @record.order_number ].compact
      user_access.orders.appointments.where(user_id: @record.user_id, order_no: numbers)
        .where("checkout->>'coupon_id' = ?", @record.id.to_s).index_by(&:order_no)
    else
      {}
    end
  end

  def benefit_event_tone(event)
    case event.action
    when "issue" then SOURCE_TONES.fetch(event.facts["source"], "blue")
    when "hold", "reserve", "request_refund" then "warning"
    when "settle", "use" then event.facts["outcome"].in?(%w[paid confirmed]) ? "success" : "secondary"
    when "refund" then event.facts["outcome"] == "success" ? "blue" : "danger"
    when "replace", "gift", "receive" then "purple"
    when "return", "return_use", "extend" then "azure"
    when "complete" then "success"
    else "secondary"
    end
  end

  def benefit_order_link(number)
    order = benefit_coupon_orders[number]
    return number unless order

    link_to number, admins_order_path(order), class: "text-break", target: "_blank", rel: "noopener"
  end

  def benefit_entry_status(entry)
    if entry.kind == "refund"
      if entry.cents.zero?
        return { "held" => "售后锁定", "confirmed" => "已作废", "failed" => "已释放", "closed" => "已调整" }.fetch(entry.state)
      end
      return { "held" => "退款处理中", "confirmed" => "已退款", "failed" => "退款失败" }.fetch(entry.state)
    end

    { "held" => "已预约", "confirmed" => "已核销", "returned" => "已退次", "closed" => "已取消" }.fetch(entry.state)
  end

  def pass_usage(groups, card)
    entries = card ? card.pass_entries.group_by(&:bucket) : {}
    remaining = card&.remaining
    groups.map do |key, group|
      rows = entries.fetch(key, [])
      confirmed = rows.select { |row| row.state == "confirmed" }
      { group: group, title: group["title"].presence || key, total: group.fetch("units"), remaining: remaining&.fetch(key),
        held: (rows.select { |row| row.state == "held" }.sum(&:units) if card),
        redeemed: (confirmed.select { |row| row.kind == "use" }.sum(&:units) if card),
        retired: (confirmed.select { |row| row.kind == "refund" }.sum(&:units) if card) }
    end
  end

  def pass_usage_notice(card)
    return "尚未发卡" unless card

    case card.status
    when "expired" then "已过期，余次不可用"
    when "refunded" then "已作废，余次不可用"
    when "gifting" then "转赠中，余次暂不可用"
    else
      "整卡冻结，余次暂不可用" if card.refund_frozen?
    end
  end

  def pass_usage_items(group)
    group.fetch("items").map do |code|
      name = group.dig("names", code) || code
      minutes = group["minutes"] || group.dig("durations", code)
      minutes ? "#{name}（#{minutes} 分钟）" : name
    end.join("、")
  end

  def pass_refund_fields(item, details: false)
    cash = item["kind"] == "pass"
    fields = cash ? { "售后编号" => item["refund_no"] } : {}
    if details || !cash
      fields["申请时间"] = admin_list_time(Time.zone.iso8601(item["requested_at"]))
      fields["处理份额"] = pass_counts(@card.groups, item["revoked_benefits"].to_h { |r| [ r["key"], r["count"] ] })
    end
    fields
  end

  def pass_entry_number(entry, sale)
    return @record.number if entry.kind == "refund" && entry.number.start_with?("benefit.")

    sale ? sale["refund_no"] : entry.number
  end

  def pass_counts(groups, counts)
    counts.map { |k, n| "#{groups.fetch(k)['title']} #{n} 次" }.join("、").presence || "不扣次数"
  end

  def benefit_event_action(event)
    outcome = event.facts["outcome"]
    case event.action
    when "issue" then SOURCES[event.facts["source"]] || "发券"
    when "hold" then @coupon ? "下单锁定" : "冻结次数"
    when "settle"
      return outcome == "paid" ? "核销" : "释放" if @coupon
      outcome == "paid" ? "付款发卡" : "取消购卡"
    when "use" then outcome == "confirmed" ? "核销" : "解冻次数"
    when "refund" then outcome == "success" ? "退款成功" : "退款失败"
    else EVENTS.fetch(event.action, "其他变动")
    end
  end

  def benefit_extension(event)
    return unless event.action == "extend" && benefit_actor_visible?(event)

    field = event.result.dig("before", "activate_by") ? "activate_by" : "expires_at"
    times = %w[before after].map { |side| event.result.dig(side, field) }
    return unless times.all?

    label = field == "activate_by" ? "激活截止" : "使用到期"
    "#{label}时间 · #{times.map { |value| admin_list_time(Time.iso8601(value).in_time_zone) }.join(' → ')}"
  rescue ArgumentError
    nil
  end

  def benefit_event_order(event)
    return unless benefit_order_visible?(@record) && @people[event.user_id]
    return if event.action.in?(%w[issue extend])

    event.number
  end

  def benefit_actor_visible?(event)
    return false unless event.actor_id && @people.key?(event.user_id) && benefit_order_visible?(@record)

    @rights.include?(:all_logs) || (@rights.include?(:own_logs) && event.actor_id == current_admin.id)
  end

  def benefit_deadline_label(row)
    !@coupon && row.pass_card && !row.pass_card.expires_at ? "激活截止" : "有效期至"
  end

  def benefit_expiry(row)
    return admin_list_time(row.expires_at) if @coupon
    card = row.pass_card
    return "—" unless card

    return "不限激活期限" unless card.expires_at || card.activate_by
    admin_list_time(card.expires_at || card.activate_by)
  end

  def benefit_quantity(row)
    return coupon_amounts(row.snapshot).join(" ") if @coupon
    return "未发卡" unless row.pass_card

    return "0 次（原卡已过期）" if row.pass_card.status == "expired"
    return "0 次（原卡已作废）" if row.pass_card.status == "refunded"

    row.pass_card.remaining.map { |name, n| "#{row.pass_card.groups[name]['title'] || name} #{n} 次" }.join("、")
  end

  def offer_disable_hint
    @coupon ? "停用后不能再领券，已发出的券仍按原规则使用。" : "停用后不能再购卡，已购套餐仍按原规则使用。"
  end

  def offer_terms(offer)
    offer_term_parts(offer).join(" ")
  end

  def offer_term_parts(offer)
    rules = offer.terms
    if offer.kind == "coupon"
      scope = { "all" => "全部项目", "items" => "指定项目", "category" => "指定分类", "plans" => "指定套餐" }.fetch(rules["scope"])
      coupon_amounts(rules) + [ scope ]
    else
      [ financial_amount(rules["price"]), "· #{rules['groups'].values.sum { |g| g['units'] }} 次" ]
    end
  end

  def coupon_amounts(rules)
    [ ("满 #{financial_amount(rules['minimum'])}" if rules["minimum"].positive?), "减 #{financial_amount(rules['discount'])}" ].compact
  end

  # Narrow columns wrap between phrases, never inside an amount or a date, and nothing is cut off.
  def benefit_phrases(parts)
    safe_join(parts.map { |part| tag.span(part, class: "d-inline-block text-nowrap") }, " ")
  end
end
