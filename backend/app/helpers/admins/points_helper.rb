module Admins::PointsHelper
  def point_actor(operation)
    return unless operation.actor_id

    @point_actors ||= begin
      logs = Points.log_scope(current_admin, user_access).where(target_type: "User", target_id: @user.id)
      Admin.where(id: logs.select(:actor_id)).select(:id, :name, :username).index_by(&:id)
    end
    actor = @point_actors[operation.actor_id]
    "#{actor.display_name} ##{actor.id}" if actor
  end

  def point_change(delta)
    tone = delta.positive? ? "text-success" : "text-danger"
    tag.span(format("%+d", delta), class: "fw-medium #{tone}") unless delta.zero?
  end

  def point_kind(op)
    return Points.title(op.kind) unless op.kind == "hold"

    case @settlements[op.id]&.kind
    when "spend" then "已转抵扣"
    when "release" then "已解除占用"
    else "占用中"
    end
  end

  def point_reason(op)
    return "订单未支付，已关闭" if op.kind == "release" && op.remark == "确认未付关单"
    return op.remark unless op.kind == "hold" && op.remark == "待确认"

    @settlements.key?(op.id) ? "下单预留积分" : "等待支付结果"
  end

  def point_batch_summary(op)
    case op.kind
    when "grant", "manual_add"
      batch = @book.batches.fetch(op.entries.first.id)
      remaining = "这笔还剩 #{batch.remaining} 分"
      batch.held.positive? ? "#{remaining}，其中 #{batch.held} 分已占用" : remaining
    when "hold"
      settlement = @settlements[op.id]
      return "预留了 #{op.amount} 分，暂时不可用" unless settlement

      "预留的 #{op.amount} 分已#{Points.title(settlement.kind)}"
    when "spend"
      "抵扣了下单时预留的 #{op.amount} 分"
    when "release"
      "已解除 #{op.amount} 分的占用"
    when "return"
      "已退回 #{op.entries.sum(&:points)} 分"
    when "revoke"
      "追回了此前赠送的 #{op.amount} 分"
    when "manual_sub"
      "从 #{op.entries.size} 笔积分中扣减了 #{op.amount} 分"
    when "expire"
      op.reference_id ? "解除占用后，#{op.amount} 分已到期" : "#{op.amount} 分已到期"
    end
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
    when "hold" then "当时预留"
    when "release" then "解除占用"
    when "revoke" then "实际扣除"
    end
  end
end
