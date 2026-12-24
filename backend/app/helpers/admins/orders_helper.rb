module Admins::OrdersHelper
  def order_badge(key, labels)
    color = case key
    when "paid", "covered", "completed" then "success"
    when "pending_payment", "pending_confirmation", "coordinating", "pending_completion", "paying", "processing" then "warning"
    when "scheduled", "in_service" then "blue"
    else "secondary"
    end
    tag.span(labels.fetch(key), class: "badge bg-#{color}-lt")
  end

  def coordination_status(order)
    deadline = Appointments::Coordination.deadline(order)
    return "已到期待复核" if deadline && deadline <= Time.current

    Appointments::Coordination::STATES.fetch(order.coordination.fetch("state", "waiting"))
  end

  def order_source(order)
    admin_app_origin(order.source.fetch("name"), order.source.fetch("appid"))
  end

  def order_amount(value)
    financial_amount(value, fallback: "待确定")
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

  def order_staff(order)
    return "服务人员 ##{order.taker_id}" if order.taker_id

    return "尚未安排" unless order.details.dig("assignment", "requested_taker_id")
    "尚未派出"
  end
end
