module Admins::MembershipsHelper
  def member_metric?(basis)
    !Memberships.policy.respond_to?(:metrics) || Memberships.policy.metrics.include?(basis)
  end

  def member_decision(choice)
    { "approve" => "审核通过", "reject" => "已驳回", "manual" => "指定等级", "recommended" => "采纳建议", "keep" => "保留当前等级" }[choice]
  end

  def member_intent(row)
    return "退回次数" if row.parent&.kind == "redemption"
    return "撤销升级" if row.parent&.kind == "purchase" && row.cents.zero?

    { "end" => "退会", "retain" => "只退差额，保留等级", "progress" => "退款后重算进度" }[row.data["intent"]]
  end

  def member_yuan(value)
    number_with_precision(value.to_d / 100, precision: 2, strip_insignificant_zeros: true)
  end

  def member_source(source)
    { "basic" => "普通", "auto" => "达标升级", "gift" => "后台赠送", "paid" => "付费购买", "manual" => "人工决定" }.fetch(source)
  end

  def member_action(action)
    { "gift" => "赠送等级", "complete" => "完成交易", "review" => "资格复核", "confirm" => "确认购买",
      "settle" => "购买结果", "request" => "售后申请", "refund" => "售后结果", "publish" => "规则生效" }.fetch(action)
  end

  def member_transaction(row)
    kind = { "purchase" => "升级", "service" => "服务", "card" => "购卡", "redemption" => "核销", "refund" => "售后" }.fetch(row.kind)
    state = { "completed" => "已完成", "created" => "待付款", "paying" => "支付中", "closed" => "已关闭",
      "reconcile" => "待核对付款", "active" => "有效", "ended" => "已退会", "success" => "已完成", "failed" => "处理失败",
      "pending" => "待审核", "approved" => "审核通过，等待处理", "rejected" => "已驳回" }.fetch(row.state)
    "#{kind} · #{state}"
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
