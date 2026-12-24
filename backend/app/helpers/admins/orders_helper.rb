module Admins::OrdersHelper
  def order_badge(key, labels)
    color = case key
    when "paid", "covered", "completed" then "success"
    when "pending_payment", "pending_settlement", "pending_confirmation", "coordinating", "pending_completion", "paying", "processing" then "warning"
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

  def checkout_fields(order)
    quote = order.checkout
    fields = { "确认时间" => admin_list_time(Time.zone.iso8601(quote.fetch("confirmed_at"))) }
    if quote["choice"] == "card"
      fields.merge!("使用次卡" => quote.fetch("name"), "项目组" => quote.fetch("group"), "权益用量" => "1 次")
    else
      fields["会员减免"] = order_amount(quote["discount"]) if quote["choice"] == "member"
      if quote["choice"] == "coupon"
        fields["优惠券"] = "#{quote["coupon_name"]} · 1 张"
        fields["用券减免"] = order_amount(quote["discount"])
      end
      fields["积分抵扣"] = "#{quote["points"]} 积分抵 #{order_amount(quote["offset"])}" if quote["points"].positive?
      fields["计价方式"] = "单次付费" if quote.fetch("discounts").empty?
    end
    fields["付款截止"] = admin_list_time(order.expires_at, fallback: "无需现金支付")
    if order.status == "pending_payment"
      fields["付款剩余"] = order_time_left(order)
      fields["人员时段"] = order.details.dig("assignment", "hold", "status") == "held" ? "已保留" : "未占用"
    end
    fields
  end

  def order_time_left(order)
    return "支付结果待核实" if order.payment_status == "paying"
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

  def order_staff(order)
    return "服务人员 ##{order.taker_id}" if order.taker_id

    return "尚未派出" if order.coordination["state"] == "checkout"
    return "尚未安排" unless order.details.dig("assignment", "requested_taker_id")
    "尚未派出"
  end
end
