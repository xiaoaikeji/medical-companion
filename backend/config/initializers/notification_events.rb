Rails.application.config.to_prepare do
  Appointments::InvitationNotice::EVENTS.each do |key, label|
    next if Appointments::BuyerNotice::EVENTS.key?(key) || key == Appointments::DispatchGroup::EVENT
    Notifications::EventCatalog.register(key, label: label, template_message: false, fields: {})
  end
  Appointments::BuyerNotice::LABELS.each do |key, label|
    Notifications::EventCatalog.register(key, label: "下单人 · #{label}", fields: Appointments::BuyerNotice.fields(key))
  end
  Notifications::EventCatalog.register("phone_authorized", label: "手机号授权成功", template_message: false, group_notice: true, fields: {
    occurred_at: { label: "授权时间", example: "2030-05-06 09:15:00", optional: true },
    app: { label: "来源小程序", example: "示例小程序", optional: true },
    user_no: { label: "用户编号", example: "12345678", optional: true },
    phone_tail: { label: "手机号尾号", example: "0123", optional: true }
  })
  Notifications::EventCatalog.register(Appointments::DispatchGroup::EVENT, label: "派单超时", template_message: false, group_notice: true, fields: {
    order_tail: { label: "订单尾号", example: "3826" }
  })
end
