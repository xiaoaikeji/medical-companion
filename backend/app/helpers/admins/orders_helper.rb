module Admins::OrdersHelper
  # Presentation only: preserve the original filter keys and domain states.
  FULFILLMENT_LABELS = Admins::OrderList::STATES.merge(
    "coordinating" => "待协调", "dispatch" => "待派单", "invited" => "待接单",
    "expired" => "接单超时", "accepted" => "已接单", "pending_completion" => "待确认完单"
  ).freeze
  COMPLETION_LABELS = Admins::OrderList::COMPLETIONS.merge("commission" => "佣金待核对").freeze
  COMPENSATION_LABELS = {
    "pending" => Admins::OrderList::CANCELLATIONS.fetch("compensation"),
    "approved" => Admins::OrderList::CANCELLATIONS.fetch("compensated"),
    "rejected" => Admins::OrderList::CANCELLATIONS.fetch("declined")
  }.freeze
  COORDINATION_LABELS = Appointments::Coordination::STATES.merge("agreed" => "待核价").freeze
  REDEMPTIONS = { "held" => "待核销", "confirmed" => "已核销", "closed" => "已释放",
    "returned" => "已退次", nil => "待核实" }.freeze

  def order_badge(key, labels)
    color = case key
    when "paid", "covered", "completed", "confirmed" then "success"
    when "pending_payment", "pending_settlement", "pending_confirmation", "coordinating", "pending_completion", "paying", "processing" then "warning"
    when "awaiting_time" then "orange"
    when "held", "settling", "review", "dispatch", "invited" then "warning"
    when "expired" then labels == FULFILLMENT_LABELS ? "danger" : "warning"
    when "accepted", "ready" then "success"
    when "unconfirmed", "missing", "consent", "waiting" then "warning"
    when nil then "danger"
    when "scheduled", "in_service" then "blue"
    else "secondary"
    end
    tag.span(labels.fetch(key), class: "badge bg-#{color}-lt")
  end

  def coordination_event(event)
    case event.action
    when "appointment.proposed" then [ :edit, "blue" ]
    when "appointment.notified" then [ :eye, "azure" ]
    when "appointment.agreed", "appointment.checkout" then [ :check, "green" ]
    when "appointment.reselect" then [ :calendar, "orange" ]
    else [ :alert, "red" ]
    end
  end

  def completion_progress(order)
    data = order.fulfillment
    return "提前结束，已处理" if data.dig("termination", "result") == "partial"
    return "误触已更正" if data.dig("termination", "result") == "not_started"
    return "中断待核实" if data["termination"]
    return "确认已暂停" if data["completion_blocks"].present?
    if data["completion_due_at"]
      return Time.zone.iso8601(data["completion_due_at"]) <= Time.current ? "到期待复核" : "确认倒计时"
    end
    return "权益待复核" if order.details.dig("benefits", "state") == "pending"
    return "佣金待核对" if order.details.dig("commission", "status").in?(%w[paused review])
    return "下单人已确认" if data["completion_method"] == "confirmed"
    "到期自动完成" if data["completion_method"] == "auto_completed"
  end

  def commission_time(stamp)
    stamp ? admin_list_time(Time.zone.iso8601(stamp)) : "待核实"
  rescue ArgumentError, TypeError
    "待核实"
  end

  def commission_badge(status)
    color = { "pending" => "blue", "paid" => "success", "settled" => "success", "paused" => "orange",
      "void" => "secondary" }.fetch(status, "danger")
    tag.span(Appointments::CommissionCheck::STATES.fetch(status, "待核实"), class: "badge bg-#{color}-lt")
  end

  def recovery_totals(book)
    { "累计核准" => financial_amount(book.approved), "已扣净额" => financial_amount(book.net), "待追回" => financial_amount(book.pending) }
  end

  def recovery_summary(book)
    return "请核实原到账和追回凭据" unless book
    recovery_totals(book).map { |label, text| "#{label} #{text}" }.join(" · ")
  end

  def recovery_history(book)
    events = book.events.map do |event|
      title = Appointments::CommissionRecovery::ACTIONS.fetch("appointment.commission_#{event['action']}")
      title += " #{financial_amount(event['amount'])}" if event["amount"]
      facts = { "经办人" => "##{event['actor_id']}" }
      facts["退款单号"] = event["refund_no"] if event["refund_no"]
      facts["争议时间"] = commission_time(event["disputed_at"]) if event["disputed_at"]
      facts.merge!("原扣款" => "##{event['debit_id']}", "冲正记录" => "##{event['fund_id']}") if event["debit_id"]
      note = Appointments::RecoveryBook.note(book.row, event)
      facts["办理依据"] = note if note.present?
      [ Time.iso8601(event["at"]), title, facts, nil ]
    end
    book.changes.each do |fund|
      next unless fund.kind == Fund::RECOVERY
      events << [ fund.created_at, "系统扣回 #{financial_amount(-fund.amount)}", { "本笔扣款" => "##{fund.id}" }, fund ]
    end
    events.sort_by(&:first).reverse
  end

  def commission_source(row) = row.supplement? ? "加时服务" : "预约服务"

  def commission_calculation(row)
    entry = row.details["commission"]
    computed = row.supplement? ? Appointments::OvertimeLedger.estimated_commission(row) : Appointments::InvitationAccess.estimate(row)&.fetch(:cents)
    fields = { "计佣依据" => commission_basis(row) }
    return fields unless computed.is_a?(Integer) && entry["cents"].is_a?(Integer) && computed != entry["cents"] &&
      entry["basis"] == row.item["price"]
    fields.merge("原计算金额" => financial_amount(computed), "变更依据" => commission_change(row, entry["cents"]))
  end

  def commission_change(row, amount)
    history = row.details.fetch("commission_adjustments", [])
    event = history.reverse.find { |item| item["amount_cents"] != item["before_cents"] && item["amount_cents"] == amount }
    if event && event["refunded"] == row.refunded && Appointments::CommissionReview.reason(row, event).present?
      return "人工复核 · 第 #{event['sequence']} 笔记录"
    end
    refund = row.refund_items.find do |item|
      item["status"] == "succeeded" && item.dig("applied", "commission", "refunded_cents") == row.refunded &&
        item.dig("applied", "commission", "commission_action") == "retain" && item.dig("applied", "commission", "commission_cents") == amount
    end
    return "退款核定 · #{refund['refund_no']}" if refund
    finding = row.supplement? ? row.details["extra_review"] : row.fulfillment["termination"]
    if finding && finding["commission_cents"] == amount && (finding["result"] || finding["decision"]) == "partial"
      return "部分履约核定 · #{row.supplement? ? '本段' : '原单中断'}记录"
    end
    "请核对原单处理记录"
  end

  def commission_basis(row)
    terms = row.checkout&.dig("commission") || {}
    if !row.supplement? && terms["mode"] == "fixed"
      return "固定 #{financial_amount(terms["fixed_cents"], fallback: "待核实")}"
    end
    rate = terms[row.supplement? ? "overtime_bps" : "rate_bps"]
    return "待核实" unless rate.is_a?(Integer) && rate.between?(0, 10000)
    "#{financial_amount(row.details.dig("commission", "basis"))} × #{number_with_precision(rate.to_d / 100, precision: 2, strip_insignificant_zeros: true)}%"
  end

  def commission_fields(row)
    return {} unless user_access.coordinate_orders?
    entry = row.details["commission"]
    if !entry && row.status.in?(%w[in_service pending_completion])
      estimate = row.supplement? ? Appointments::OvertimeLedger.estimated_commission(row) : Appointments::InvitationAccess.estimate(row)&.fetch(:cents)
      return { "预估佣金" => financial_amount(estimate, fallback: "待核实") }
    end
    return {} unless entry
    fields = { "佣金进度" => commission_badge(entry["status"]), **commission_calculation(row),
      "核定佣金" => financial_amount(entry["cents"], fallback: "待核实"), "约定结算日" => commission_time(entry["settle_at"]) }
    if entry["status"].in?(%w[paid settled])
      fund = @commission_funds[row.id]
      if fund && fund.user_id == row.details["commission_payee_id"] && fund.amount == entry["cents"]
        fields["实际到账"] = "#{financial_amount(fund.amount)} · #{admin_list_time(fund.created_at)}"
      else
        fields["到账凭证"] = "待核账"
      end
    end
    fields
  end

  def overtime_commission_result(plan, paid)
    value = order_amount(plan["commission_cents"]) if plan["commission_cents"]
    case plan["commission_action"]
    when "void" then "不计佣金"
    when "proposal" then "建议保留 #{value}"
    when "retain" then plan["commission_cents"].zero? ? "不保留佣金" : "保留 #{value}"
    else paid ? "另行复核" : "暂缓结算，待核实"
    end
  end

  def overtime_refund_changes(data, plan)
    cash = data.fetch("cash")
    commission = data.fetch("commission")
    amount = plan["amount_cents"]
    net = cash["paid_cents"] - cash["refunded_cents"]
    rows = [ [ "本段净实付", order_amount(net), amount ? order_amount(net - amount) : "待定" ] ]
    if cash["usage"] == "unused"
      return rows << [ "本段佣金", "不计佣金", "不计佣金", "未使用" ]
    end

    state = Appointments::CommissionCheck::STATES.fetch(commission["status"], "预估")
    current = commission["cap"] ? "#{state} #{order_amount(commission['cap'])}" : "待核实"
    detail = if commission["paid"]
      "原到账不变，追回须另行核准"
    elsif plan["commission_action"] == "retain" && plan["commission_cents"].positive?
      "达到结算条件后再入账"
    end
    rows << [ "本段佣金", current, overtime_commission_result(plan, commission["paid"]), detail ]
  end

  def service_review_step(error, draft)
    return 1 if error.blank?
    return 3 if error.include?("原因") && !draft
    return 1 unless draft
    return 1 if error.include?("拟退金额") || error.in?(%w[请核对责任 请核实责任归属])
    return 1 if draft["amount"].present? && !draft["amount"].match?(/\A\d{1,17}(?:\.\d{1,2})?\z/)

    2
  end

  def service_review_options(choices, suggestion, selected)
    options = [ [ "按建议 · #{suggestion}", "" ] ] + choices.map { |code, label| [ label, code ] }
    if selected.present? && !choices.key?(selected)
      # Keep an obsolete manual choice visibly invalid until the operator selects a replacement.
      options.unshift([ "原选择已失效，请重新选择", "unavailable", { disabled: true } ])
      selected = "unavailable"
    end
    options_for_select(options, selected)
  end

  def service_level_progress(level, value)
    level["metric"] == "count" ? "#{value} 次" : order_amount(value)
  end

  def service_coupon_state(coupon)
    return "已处理" if coupon["handled"]
    return "其他申请已占用" if coupon["reserved"]

    coupon["expired"] ? "已过期" : "原券有效"
  end

  def service_review_changes(data, plan)
    cash = data.fetch("cash")
    rows = []
    rows << [ "用户净实付", order_amount(cash["paid_cents"] - cash["refunded_cents"]), order_amount(data["net"]) ] if cash["paid_cents"].positive?
    available = data.dig("grant", "available") || data.dig("points", "available")
    if available && plan["expected_points"]
      details = []
      details << "退回抵扣 #{plan['return_points']} 分" if plan["return_points"]
      details << "实际可返 #{plan['credited_points']} 分" if plan["credited_points"] != plan["return_points"]
      details << "收回赠分 #{plan['revoke_points']} 分" if plan["revoke_points"]
      details << "豁免 #{plan['waived_points']} 分" if plan["waived_points"].to_i.positive?
      details << "欠分 #{-plan['expected_balance']} 分" if plan["expected_balance"].to_i.negative?
      rows << [ "可用积分", "#{available} 分", "#{plan['expected_points']} 分", details.join("，") ]
    end
    if (coupon = data["coupon"])
      detail = "原减 #{order_amount(coupon['discount'])}"
      detail += "，补发后有效 #{coupon['reissue_days']} 天" if plan["coupon_action"] == "reissue"
      rows << [ coupon["name"], service_coupon_state(coupon), Appointments::RefundReview::COUPONS[plan["coupon_action"]], detail ]
    end
    if (level = data["level"])
      before, after = %w[before after].map { |key| service_level_progress(level, level[key][level["metric"]]) }
      warning = "会员进度有差异，需复核" if level["uncertain"] || level.dig("evidence", "missing").positive?
      if data["card"] && level["booked"] && plan["amount_cents"] && level["before"]["amount"] - level["after"]["amount"] != plan["amount_cents"]
        projection = "含同账号其他退款影响"
      end
      detail = warning || (projection if level["metric"] == "amount")
      rows << [ "会员进度", "#{before} · #{level['name']}", "#{after} · #{level['options'][plan['level']]}", detail, warning.present? ]
    end
    if (card = data["card"])
      card["counts"].each do |key, count|
        left = card["remaining"].fetch(key)
        rows << [ @card.groups[key]["title"], "#{left} 次", "#{left - count} 次", "本次作废 #{count} 次" ]
      end
      rows << [ "卡状态", card["state"] == "retired" ? "已作废" : "原卡",
        card["action"] == "void" || card["state"] == "retired" ? "已作废" : "保留原卡" ]
      if data.dig("level", "booked") && data.dig("level", "metric") != "amount"
        rows << [ "累计消费", order_amount(data.dig("level", "before", "amount")), order_amount(data.dig("level", "after", "amount")), projection ]
      end
      return rows
    end
    commission = data.fetch("commission")
    current = commission["original"] ? order_amount(commission["original"]) : financial_amount(commission["estimate"], fallback: "待核实")
    retained = plan["commission_cents"]
    detail = "责任待核实" if data["party"] == "unknown" && !retained
    detail = "已到账，追回另核" if commission["paid"]
    outcome = retained ? "拟保留 #{order_amount(retained)}" : (commission["paid"] ? "待复核" : "暂缓结算")
    rows << [ "服务佣金", current, outcome, detail ]
  end

  def service_plan_summary(review, plan)
    summary = []
    summary << "返抵扣分 #{plan['return_points']} 分" if plan.key?("return_points")
    summary << "扣赠分 #{plan['revoke_points']} 分" if plan.key?("revoke_points")
    summary << Appointments::RefundReview::COUPONS[plan["coupon_action"]] if plan["coupon_action"]
    if plan["level"]
      action = plan["level"] == review.dig("level", "code") ? "保留" : "拟调整至"
      summary << "#{action}#{review.dig('level', 'options', plan['level'])}"
    end
    commission = plan["commission_cents"]
    summary << (commission ? "佣金拟保留 #{order_amount(commission)}" : "佣金待复核") unless review["card"]
    summary.join("，")
  end

  def service_applied_summary(item)
    done = item["applied"]
    return unless done
    facts = []
    facts << "抵扣分已返 #{done.dig('points', 'credited')} 分" if done["points"]
    facts << Appointments::RefundReview::COUPONS[done.dig("coupon", "action")] if done["coupon"]
    if (grant = done["grant"])
      facts << "赠分扣回 #{grant['revoked']} 分"
      facts << "豁免 #{grant['waived']} 分" if grant["waived"].positive?
    end
    facts << "消费进度已冲减 #{order_amount(done.dig('progress', 'cents'))}" if done["progress"]
    facts << "资格已复核" if done["level"]
    if (decision = done["commission"])
      facts << case decision["commission_action"]
      when "retain" then "佣金核定保留 #{order_amount(decision['commission_cents'])}"
      when "proposal" then "已到账佣金另核追回"
      else "佣金待复核"
      end
    end
    facts.compact.join("，").presence
  end

  def service_follow_up(order, item)
    return if item["issue"]
    return "service_benefits" if item["status"] == "succeeded" && item["follow_up"].present?
    if item["status"] == "failed" && item["channel_state"] == "CLOSED" && item["verified_at"] &&
        order.service_refunds.none? { |row| row["previous_refund_no"] == item["refund_no"] } &&
        order.refund_items.none? { |row| row["issue"] || row["status"].in?(%w[processing unknown pending]) }
      "service_reapply"
    end
  end

  def appointment_refund_label(order)
    return "退款中" if order.service_refunds.any? { |row| row["status"].in?(%w[processing unknown]) }
    return "售后待审核" if order.service_refund_pending?
    return "核准待出款" if order.service_refund_approved?
    return "售后已驳回" if order.service_refund_rejected? && order.refund_status == "none"
    return "退款失败" if order.cancellation_request&.dig("status") == "failed"
    return "全退已核准" if order.cancellation_request&.dig("status") == "approved"
    return "全退待办理" if order.cash_refund_pending?
    return "待核实全退" if order.details.dig("change", "state") == "refund" && order.refund_status == "none"

    order_badge(order.refund_status, Order::REFUNDS)
  end

  def benefit_return_summary(plan)
    parts = []
    if plan.key?("credited_points")
      parts << "返还 #{plan['credited_points']} 分"
      skipped = plan.fetch("discarded").values.sum
      parts << "#{skipped} 分已失效" if skipped.positive?
    end
    parts << Appointments::RefundReview::COUPONS[plan["coupon_action"]] if plan["coupon_action"]
    parts.compact.join(" · ")
  end

  def benefit_coupon_state(facts)
    return "已补发新券 ##{facts['replaced']}" if facts["replaced"]
    return "原券已退，已用于其他订单" if facts["reused"]
    return "原券已退，不能再补发" if facts["handled"]
    return "待补办，保留原核准方案" if facts["reserved"]
    return "已过期，不能退原券" if facts["expired"]

    "有效至 #{admin_list_time(Time.zone.iso8601(facts['expires_at']))}"
  end

  def order_list_progress(order)
    case order.details.dig("redemption", "state")
    when "requested" then return "退次待审核"
    when "rejected" then return "退次已驳回"
    when "succeeded" then return "已退次"
    end
    case order.details.dig("benefit_review", "state")
    when "requested" then return "权益待审核"
    when "pending" then return "权益待处理"
    when "rejected" then return "权益已驳回"
    end
    items = order.service_refunds
    return "退款待核账" if items.any? { |r| r["issue"] }
    return "权益待处理" if items.any? { |r| r["follow_up"].present? }
    return "退款失败" if items.last&.dig("status") == "failed"
    progress = completion_progress(order)
    return progress if progress
    return "取消待核账" if order.cancellation.present? && order.payment["issue"]
    return "退款待核账" if order.refund_items.any? { |item| item.is_a?(Hash) && item["kind"] == "cancellation" && item["issue"] }
    return "权益待处理" if order.cancellation_request&.dig("follow_up").present?
    case order.cancellation_request&.dig("status")
    when "processing" then return "退款处理中"
    when "failed" then return "待重新申请"
    when "succeeded" then return "退款成功"
    when "approved" then return "已核准待出款"
    when "requested" then return "退款待审核" unless order.fulfillment["started_at"]
    end
    return "先核前笔退款" if order.cancellation["route"] == "pending"
    return "待核实全退" if order.details.dig("change", "state") == "refund"
    if order.cancellation.present?
      return "取消待核账" if order.status == "pending_payment" || order.payment["issue"]
      return "权益待返还" if order.payment_status == "covered" && order.details.dig("unfulfilled", "benefits_pending")
      return "责任待核实" if order.cancellation["party"] == "unknown"
      return "待核实全退" if order.paid > order.refunded
    end
    # A confirmed plan stays on the order after settlement. Show the current
    # checklist here and retain that earlier decision in the detail history.
    return Appointments::Materials::LABELS.fetch(order.material_key, "—") if order.material_key
    return coordination_status(order) if order.status == "coordinating" || order.coordination.present?

    "—"
  end

  # Keep the existing progress projection; only compact its authorized
  # display items. Open complaints are shown at their actual handling stage.
  def order_progress_items(order, cases, rows)
    items = []
    opened = cases.select(&:open?)
    if opened.any?
      late = opened.any? { |task| task.overdue?(:response) || task.overdue?(:feedback) }
      label = if late
        "投诉超时"
      elsif opened.any? { |task| task.item["status"] == "pending" }
        "投诉待回应"
      else
        "投诉处理中"
      end
      items << { label: label, tone: late ? "text-danger" : "text-primary" }
    end
    progress = order_list_progress(order)
    if progress != "—" || order.material_overdue
      label = progress
      label += "（补交超时）" if order.material_overdue
      item = { label: label, tone: ("text-danger" if order.material_overdue) }
      # Do not put time-critical materials behind an optional summary.
      order.material_overdue ? items.unshift(item) : items << item
    end
    if user_access.coordinate_orders?
      controls = order.details.fetch("review_controls", {}).values
      if controls.any? { |c| c.dig("follow_up", "status").in?(%w[pending processing]) }
        items << { label: "差评待跟进", tone: "text-primary" }
      end
      if controls.any? { |c| c.fetch("appeals", {}).values.any? { |a| a["status"].in?(%w[pending processing]) } }
        items << { label: "申诉待办理", tone: "text-primary" }
      end
      if order.compensation
        items << { label: COMPENSATION_LABELS.fetch(order.compensation["status"]) { "补偿#{Appointments::Compensation::STATES[order.compensation['status']]}" }, tone: "text-primary" }
      end
    end
    if (extra = extra_progress(order, rows))
      items << { label: extra, tone: "text-primary" }
    end
    items
  end

  def segment_status(row)
    return "待核账" if row.payment_review?
    return "部分履行，已完单" if row.status == "completed" && row.details["partial"]
    return "部分履行，已定额" if row.details.dig("extra_review", "commission_cents")
    if row.details.dig("extra_review", "decision") == "unused"
      return row.refund_status == "full" ? "未使用，已全退" : "未使用，待全退"
    end
    return "部分履行，待定额" if row.details["extra_review"]
    return "收款待核实" if row.details["extension_state"] == "review"
    return "部分履行待核实" if row.details["partial"]
    { "scheduled" => "已付待履行", "in_service" => "加时中", "pending_payment" => "待补款",
      "pending_completion" => "本段已结束", "completed" => "已完成", "cancelled" => "已关闭" }.fetch(row.status, "待核实")
  end

  def extra_progress(order, rows)
    return "原服务待核实" if order.details["overtime_problem"]
    if (offer = order.details["overtime_offer"])
      return offer["buyer"] && offer["worker"] ? "待确认补款" : "加时待确认"
    end
    return if rows.blank?
    states = rows.map { |row| segment_status(row) }
    return "加时待核实" if states.any? { |s| s.match?(/待核/) }
    refunds = rows.flat_map(&:overtime_refunds)
    return "加时退款待核账" if refunds.any? { |item| item["issue"] || item["status"].in?(%w[unknown pending]) }
    return "加时退款中" if refunds.any? { |item| item["status"] == "processing" }
    return "加时佣金待复核" if refunds.any? { |item| item["follow_up"].present? }
    return "加时退款待审" if refunds.any? { |item| item["status"] == "requested" }
    return "加时待出款" if refunds.any? { |item| item["status"] == "approved" }
    return "加时退款失败" if rows.any? { |r| r.overtime_refunds.last&.dig("status") == "failed" }
    return "加时已驳回" if refunds.last&.dig("status") == "rejected"
    return "加时待退费" if rows.any? { |r| (review = r.details["extra_review"]) && (!review["refund_due"] || review["refund_due"] > r.refunded) }
    return "加时待补款" if states.include?("待补款")
    return "加时中" if states.include?("加时中")
    return "加时佣金待复核" if rows.any? { |row| row.details.dig("commission", "status").in?(%w[paused review]) }
    return "加时已退款" if refunds.any? { |item| item["status"] == "succeeded" }
    minutes = Appointments::OvertimeLedger.new(order, rows).minutes
    minutes.positive? ? "加时 #{minutes} 分钟" : "补款已关闭"
  end

  def coordination_status(order)
    deadline = Appointments::Coordination.deadline(order)
    return "已到期待复核" if deadline && deadline <= Time.current

    COORDINATION_LABELS.fetch(order.coordination.fetch("state", "waiting"))
  end

  def order_source(order)
    admin_app_origin(order.source.fetch("name"), order.source.fetch("appid"))
  end

  def order_amount(value)
    financial_amount(value, fallback: "待确定")
  end

  def checkout_fields(order)
    quote = order.checkout
    return { "计价状态" => "待核价", "付款时限" => "未开始" } unless quote

    fields = {}
    if quote["choice"] == "card"
      fields.merge!("结算方式" => "次卡抵扣", "使用次卡" => quote.fetch("name"), "项目组" => quote.fetch("group"),
        "使用次数" => "#{quote.fetch("units")} 次", "核销状态" => order_badge(@redemption.presence_in(REDEMPTIONS.keys), REDEMPTIONS))
    else
      fields["结算方式"] = order.payable.zero? ? "优惠全额抵扣" : "单次付费"
      fields["会员减免"] = order_amount(quote["discount"]) if quote["choice"] == "member"
      if quote["choice"] == "coupon"
        fields["优惠券"] = "#{quote["coupon_name"]} · 1 张"
        fields["用券减免"] = order_amount(quote["discount"])
      end
      fields["积分抵扣"] = "#{quote["points"]} 积分抵 #{order_amount(quote["offset"])}" if quote["points"].positive?
    end
    fields["确认时间"] = admin_list_time(Time.zone.iso8601(quote.fetch("confirmed_at")))
    fields["付款截止"] = admin_list_time(order.expires_at) if order.expires_at
    fields["付款剩余"] = order_time_left(order) if order.status == "pending_payment" && order.payment_status == "unpaid" && !order.payment["closing"]
    fields["付款时间"] = admin_list_time(order.paid_at) if order.paid_at
    fields["结清时间"] = admin_list_time(Time.iso8601(order.payment["covered_at"])) if order.payment["covered_at"]
    fields["关单时间"] = admin_list_time(Time.iso8601(order.payment["closed_at"])) if order.payment["closed_at"]
    if order.status.in?(%w[pending_payment pending_confirmation]) || order.details.dig("assignment", "hold")
      fields["人员时段"] = case order.assignment["status"]
      when "invited" then order.active_invitation?(order.assignment["attempt_no"]) ? "已保留，待接单" : "已释放"
      when "withdrawn", "declined" then "已释放"
      when "accepted" then "已接单占用"
      else { "held" => "已保留", "released" => "已释放" }.fetch(order.assignment.dig("hold", "status"), "未占用")
      end
    end
    fields
  end

  def order_time_left(order)
    seconds = order.expires_at - Time.current
    return "已到期，待核实支付结果" unless seconds.positive?

    "#{(seconds / 60).ceil} 分钟"
  end

  def order_name(name)
    first = name.to_s.strip.first
    first&.match?(/\p{L}/) ? "#{first}＊＊" : "＊＊"
  end

  def order_contact(contact)
    phone = contact.fetch("phone").gsub(/\D/, "")
    tail = phone.last(4) if user_access.mobile? && phone.length > 4
    [ order_name(contact["name"]), ("尾号 #{tail}" if tail) ].compact.join(" · ")
  end

  def arrangement_state(order)
    order.fulfillment_key.presence_in(Admins::OrderList::ARRANGEMENTS.keys)
  end

  def fulfillment_badge(order)
    order_badge(order.fulfillment_key, FULFILLMENT_LABELS)
  end

  def material_choice(data, type)
    return unless data
    return "view" if data["view_documents"].include?(type)

    data["required_documents"].include?(type) ? "save" : "none"
  end

  def order_staff(order)
    case arrangement_state(order)
    when "invited" then return "待人员接单 · ##{order.taker_id}"
    when "expired" then return "已超时，待系统撤回"
    when "accepted" then return "人员已接单 · ##{order.taker_id}"
    end
    return "待核账，暂停安排" if order.status == "pending_confirmation" && order.payment_review?
    return "服务人员 ##{order.taker_id}" if order.taker_id

    if order.status == "pending_confirmation" && (handoff = order.details.dig("assignment", "handoff"))
      return Appointments::Settlement::HANDOFFS.fetch(handoff, "待核实安排")
    end
    return "已取消" if order.status == "cancelled"
    return "尚未派出" if order.coordination["state"] == "checkout"
    return "尚未安排" unless order.details.dig("assignment", "requested_taker_id")
    "尚未派出"
  end
end
