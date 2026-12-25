module Admins::MembershipsHelper
  def member_level_threshold(item, basis)
    return "未设置" unless item[basis]

    "#{basis == 'count' ? '完成' : '消费'} #{member_progress(item[basis], basis)}"
  end

  def member_progress_hints
    defaults = { "升级依据" => "自动升级只看这里选中的一项，不会同时要求次数和金额。",
      "有效次数" => "符合升级条件的有效完成次数。退回的次数不再计算。",
      "累计消费" => "计入升级的实际付款总额，已扣除成功退款的金额。",
      "项目例外" => "这些项目按单独设置的规则优惠，其他项目按等级规则执行。" }
    return defaults unless Memberships.policy.respond_to?(:progress_hints)

    defaults.merge(Memberships.policy.progress_hints)
  end

  def member_review_hints(proposal)
    basis = proposal["basis"]
    before = member_progress(@status[:progress][basis], basis)
    after = member_progress(proposal["progress"][basis], basis)
    unit = basis == "count" ? "有效次数" : "消费金额"
    { "预计剩余进度" => "现在有 #{before} 计入升级。如果这笔和其他待处理的退款、退次都成功，预计还剩 #{after}。审核时不会扣减。",
      "退款后进度" => "按实际退款或退次结果重新计算后，还能计入升级的#{unit}。",
      "当前等级门槛" => "按现在的规则，自动升到这个等级至少需要的#{unit}。低于门槛也不会自动降级。",
      "按进度可达" => "只看升级条件，这位用户能达到的最高等级。赠送和付费获得的等级另算。",
      "已享会员优惠" => "用户在这次获得等级后，使用会员优惠省下的钱。只统计能确认的部分，退款时不扣这笔钱。",
      "本单剩余实付" => "这笔会费实际支付的钱减去已退金额，不包括升级时抵扣的金额。" }
  end

  def member_metric?(basis)
    !Memberships.policy.respond_to?(:metrics) || Memberships.policy.metrics.include?(basis)
  end

  def member_decision(choice)
    { "approve" => "审核通过", "reject" => "已驳回", "manual" => "指定等级", "recommended" => "采纳建议", "keep" => "保留当前等级" }[choice]
  end

  def fee_level(fact)
    "#{@account.rules.level(fact.fetch('level'))['name']}（#{member_source(fact['source'])}）"
  end

  def fee_outcome(basis)
    before = basis.fetch("current")
    after = basis.fetch("after")
    effect = before == after ? "仍为#{fee_level(before)}" : "#{fee_level(before)} → #{fee_level(after)}"
    credit = basis["mode"] == "full" ? "当前按全价升级，不抵扣" :
      "下次升级最多抵 #{financial_amount(basis['after_credit'])}"
    { "会员变化" => effect, "以后抵扣" => credit }
  end

  def member_intent(row)
    return MembershipFees::Plan::INTENTS[row.data["intent"]] if row.parent&.fee_purchase?
    return "退回次数" if row.parent&.kind == "redemption"
    return "撤销升级" if row.parent&.kind == "purchase" && row.cents.zero?

    { "end" => "退会", "retain" => "只退差额，保留等级", "progress" => "退款后重算进度" }[row.data["intent"]]
  end

  def member_yuan(value)
    financial_amount(value, unit: false, fallback: nil)
  end

  def member_source(source)
    { "basic" => "普通", "auto" => "达标升级", "gift" => "后台赠送", "paid" => "付费购买", "manual" => "人工决定" }.fetch(source)
  end

  def member_action(action)
    { "gift" => "赠送等级", "complete" => "完成交易", "review" => "资格复核", "confirm" => "确认购买",
      "settle" => "购买结果", "request" => "售后申请", "refund" => "售后结果", "publish" => "规则生效" }.fetch(action)
  end

  def member_transaction_kind(row)
    { "purchase" => "升级", "service" => Memberships.business_name, "card" => "购卡", "redemption" => "核销", "refund" => "售后" }.fetch(row.kind)
  end

  def member_transaction_state(row)
    { "completed" => "已完成", "created" => "待付款", "paying" => "支付中", "closed" => "已关闭",
      "reconcile" => "待核对付款", "active" => "有效", "ended" => "已退会", "success" => "已完成", "failed" => "处理失败",
      "pending" => "待审核", "approved" => "审核通过，等待处理", "rejected" => "已驳回" }.fetch(row.state)
  end

  def member_exceptions(item)
    item["exceptions"] || item.fetch("overrides", {}).map do |id, rule|
      rule == "off" ? "#{id} 关闭" : "#{id} #{member_yuan(rule['minimum'])} #{member_yuan(rule['discount'])}"
    end.join("\n")
  end

  def member_progress(value, basis)
    basis == "amount" ? financial_amount(value) : "#{value} 次"
  end
end
