module Admins::PointsHelper
  def point_filter_rows(filters, apps, app_key:)
    types = Points::KINDS.keys.index_with { |kind| Points.title(kind) }
    types["return"] = "退回抵扣" if Points.policy == PeizhenPoints
    rows = [ { label: "变动类型", key: :kind, options: types, selected: filters[:kind] } ]
    rows << { label: "来源应用", key: app_key, options: apps, selected: filters[app_key] } if apps.any?
    rows
  end

  def point_hints
    @point_hints ||= {
      "账面#{Points.label}" => "已入账的余额，包含冻结和已到期待清理的部分。",
      "可用#{Points.label}" => "现在能用的数量，已扣除冻结和到期待清理的部分。",
      "冻结#{Points.label}" => "暂时冻结，未从账面扣减。付款后抵扣，确认关单后解冻。",
      "即将到期" => "从现在起 #{Points::AccountPage.days} 天内到期的可用数量，不含已冻结、已到期和永久有效的部分。"
    }
  end

  def point_delta(op)
    op.kind.in?(%w[hold release]) ? op.amount : point_change(op.entries.sum(&:points)) || "0"
  end

  def point_actor(operation)
    return unless operation.actor_id

    @point_actors ||= begin
      logs = Points.log_scope(current_admin, user_access).where(target_type: "User", target_id: @user.id)
      Admin.where(id: logs.select(:actor_id)).select(:id, :name, :username).index_by(&:id)
    end
    actor = @point_actors[operation.actor_id]
    "#{actor.display_name} ##{actor.id}" if actor
  end

  def point_audit_visible?(op)
    rights = Points.access(current_admin, user_access)
    rights.include?(:all_logs) || (rights.include?(:own_logs) && op.actor_id == current_admin.id)
  end

  def point_change(delta)
    tone = delta.positive? ? "text-success" : "text-danger"
    tag.span(format("%+d", delta), class: "fw-medium #{tone}") unless delta.zero?
  end

  def point_kind(op)
    return "权益退分" if op.kind == "return" && op.order_id && Appointments::BenefitRequest::NUMBER.match?(op.number)
    return Points.title(op.kind) unless op.kind == "hold"

    case @settlements[op.id]&.kind
    when "spend" then "已抵扣"
    when "release" then "已解冻"
    else "冻结中"
    end
  end

  def point_kind_badge(op)
    kind = op.kind == "hold" ? @settlements[op.id]&.kind || "hold" : op.kind
    tone = { "grant" => "green", "manual_add" => "teal", "manual_sub" => "pink", "return" => "cyan", "revoke" => "orange",
      "hold" => "yellow", "spend" => "blue" }.fetch(kind, "secondary")
    tag.span(point_kind(op), class: "badge bg-#{tone}-lt text-wrap")
  end

  def point_reason(op)
    return "受限应用记录" if op.appid && (@names ? !@names.key?([ op.platform, op.appid ]) : !@origins&.key?(op.appid))
    return "后台调整" if op.source == "admin" && !point_audit_visible?(op)
    return "订单未支付，已关闭" if op.kind == "release" && op.remark == "确认未付关单"
    return op.remark unless op.kind == "hold" && op.remark == "待确认"

    "下单冻结#{Points.label}"
  end

  def point_batch_summary(op)
    case op.kind
    when "grant", "manual_add"
      point_batch_usage(@book.batches.fetch(op.entries.first.id))
    when "hold"
      point_freeze_summary(op)
    when "spend"
      "订单支付使用 #{op.amount} #{Points.unit}（对应冻结 ##{op.reference_id}）"
    when "release"
      "订单关闭，已解冻 #{op.amount} #{Points.unit}"
    when "return"
      "已退回 #{op.entries.sum(&:points)} #{Points.unit}"
    when "revoke"
      "追回了此前赠送的 #{op.amount} #{Points.unit}"
    when "waive"
      "本人注销时放弃 #{op.amount} #{Points.unit}"
    when "manual_sub"
      "从 #{op.entries.size} 笔#{Points.label}中扣减了 #{op.amount} #{Points.unit}"
    when "expire"
      op.reference_id ? "解冻后，#{op.amount} #{Points.unit}已到期" : "#{op.amount} #{Points.unit}已到期"
    end
  end

  def point_batch_usage(batch)
    available = batch.expired?(@book.now) ? 0 : batch.free
    return "本笔 #{available} #{Points.unit}全部可用" if available == batch.entry.points

    debits = point_batch_debits[batch.entry.id]
    amounts = {
      "已用" => debits["spend"], "人工扣减" => debits["manual_sub"], "已追回" => debits["revoke"],
      "注销放弃" => debits["waive"],
      "抵扣欠分" => batch.entry.points - batch.remaining - debits.values.sum,
      "已到期" => debits["expire"] + batch.free - available, "冻结" => batch.held
    }
    parts = amounts.filter_map { |label, n| "#{label} #{n} #{Points.unit}" if n.positive? }
    usage = available.positive? ? "其中 #{available} #{Points.unit}可用" : "当前可用 0 #{Points.unit}"
    [ "本笔到账 #{batch.entry.points} #{Points.unit}", usage, *parts ].join("，")
  end

  def point_relation(op)
    if (settlement = @settlements[op.id])
      return "对应的#{Points.title(settlement.kind)}记录 ##{settlement.id}"
    end
    return unless op.reference_id && op.source != "admin"

    original = @book.operations.fetch(op.reference_id)
    "对应的#{Points.title(original.kind)}记录 ##{original.id}"
  end

  def point_source_batch(id)
    entry = @book.batches.fetch(id.to_i).entry
    "操作 ##{entry.point_operation_id} 的入账批次 ##{entry.id}"
  end

  def point_allocation_action(op)
    case op.kind
    when "hold" then "当时冻结"
    when "release" then "解冻"
    when "revoke" then "实际扣除"
    end
  end

  private

  def point_freeze_summary(op)
    settlement = @settlements[op.id]
    case settlement&.kind
    when "spend" then "付款成功，已扣除 #{op.amount} #{Points.unit}（见 ##{settlement.id}）"
    when "release" then "订单关闭，已解冻 #{op.amount} #{Points.unit}（见 ##{settlement.id}）"
    else
      return "支付结果待核实，仍冻结 #{op.amount} #{Points.unit}" if op.deadline && op.deadline <= @book.now

      "等待付款，已冻结 #{op.amount} #{Points.unit}"
    end
  end

  # Use the full snapshot even when the corresponding debit is on another page.
  # A refund recovery references the original grant but may debit other credits.
  def point_batch_debits
    @point_batch_debits ||= begin
      totals = Hash.new { |hash, id| hash[id] = Hash.new(0) }
      @book.operations.each_value do |op|
        case op.kind
        when "spend", "revoke"
          op.allocation.each { |id, n| totals[id.to_i][op.kind] += n }
        when "manual_sub", "expire", "waive"
          op.entries.each { |entry| totals[entry.source_id][op.kind] -= entry.points }
        end
      end
      totals
    end
  end
end
