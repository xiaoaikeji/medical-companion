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

  def point_batch_summary(op)
    if op.entries.many?
      "#{op.entries.size} 条明细"
    elsif (entry = op.entries.first)
      if entry.points.positive?
        batch = @book.batches.fetch(entry.id)
        parts = [ "批次 ##{entry.id}", "剩余 #{batch.remaining}" ]
        parts << "占用 #{batch.held}" if batch.held.positive?
        parts.join(" · ")
      else
        "来源批次 ##{entry.source_id} · 明细 ##{entry.id}"
      end
    else
      "#{op.allocation.size} 个分配批次"
    end
  end
end
