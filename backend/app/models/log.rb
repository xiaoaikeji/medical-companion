class Log < ApplicationRecord
  OPERATION_EVENTS = {
    [ "notification", "notification.group_create" ] => "新增通知模板",
    [ "notification", "notification.group_update" ] => "编辑通知模板",
    [ "notification", "notification.group_enable" ] => "启用通知模板",
    [ "notification", "notification.group_disable" ] => "停用通知模板",
    [ "poster", "poster.save" ] => "保存通用海报",
    [ "poster", "poster.delete" ] => "删除通用海报",
    [ "wechat", "wechat.reply_card_cover_upload" ] => "上传小程序卡片封面",
    [ "notification", "notification.template_unbind" ] => "解除微信模板绑定",
    [ "notification", "notification.retry" ] => "补发失败通知",
    [ "notification", "notification.reply_save" ] => "保存回复内容",
    [ "notification", "notification.rules_save" ] => "保存自动回复规则",
    [ "notification", "notification.code_bind" ] => "配置渠道码回复",
    [ "notification", "notification.template_bind" ] => "配置微信模板消息",
    [ "wechat", "wechat.channel_qrcode_create" ] => "新增公众号渠道二维码",
    [ "wechat", "wechat.fan_sync" ] => "同步公众号粉丝",
    [ "wechat", "wechat.fan_user_merge" ] => "归并重复粉丝账号",
    [ "wechat", "wechat.menu_publish" ] => "发布公众号菜单",
    [ "wechat", "wechat.menu_pull" ] => "读取公众号菜单",
    [ "wechat", "wechat.menu_media" ] => "上传公众号菜单素材",
    [ "wechat", "wechat.notification_settings" ] => "修改微信通知设置",
    [ "wechat", "wechat.authorize" ] => "发起平台授权",
    [ "wechat", "wechat.authorized" ] => "完成平台授权",
    [ "wechat", "wechat.open_platform_create" ] => "创建开放平台账号",
    [ "wechat", "wechat.open_platform_bind" ] => "绑定开放平台账号",
    [ "wechat", "wechat.open_platform_unbind" ] => "解绑开放平台账号",
    [ "wechat", "wechat.open_platform_sync" ] => "同步开放平台绑定",
    [ "wechat", "wechat.qrcode_refresh" ] => "刷新小程序码缓存",
    [ "wechat", "wechat.plugin_apply" ] => "申请使用插件",
    [ "wechat", "wechat.plugin_update" ] => "更新插件版本",
    [ "wechat", "wechat.plugin_unbind" ] => "解除插件",
    [ "wechat", "wechat.plugin_verify" ] => "核实插件版本",
    [ "app", "app.create" ] => "新增应用",
    [ "app", "app.user_sharing" ] => "修改用户共享",
    [ "app", "app.update" ] => "修改应用资料、密钥或状态",
    [ "app", "app.destroy" ] => "删除应用",
    [ "app", "app.page_presentation" ] => "修改小程序外观和底部导航",
    [ "app", "link.create" ] => "新增小程序页面配置",
    [ "app", "link.update" ] => "修改小程序页面配置",
    [ "app", "link.reorder" ] => "调整小程序页面配置顺序",
    [ "app", "link.enable" ] => "启用小程序页面配置",
    [ "app", "link.disable" ] => "停用小程序页面配置",
    [ "app", "link.destroy" ] => "删除小程序页面配置",
    [ "security", "admin.sign_in" ] => "管理员登录",
    [ "security", "admin.sign_out" ] => "管理员退出",
    [ "security", "admin.create" ] => "新增管理员",
    [ "security", "admin.update" ] => "修改管理员",
    [ "security", "admin.password" ] => "修改本人密码",
    [ "security", "storage_settings.update" ] => "修改存储配置",
    [ "security", "storage_settings.refresh" ] => "刷新存储客户端",
    [ "settings", "directory.same_site_minutes" ] => "修改同一院区间隔",
    [ "settings", "directory.other_site_minutes" ] => "修改不同地点间隔",
    [ "settings", "directory.verify_mobile" ] => "修改下单手机号验证要求",
    [ "settings", "directory.complete_hours" ] => "修改自动完单时限",
    [ "settings", "directory.wait_minutes" ] => "修改失联等待时长",
    [ "settings", "directory.material_minutes" ] => "修改材料补交时限",
    **Directory::BuyerNoticeRules::LABELS.to_h { |key, label| [ [ "settings", "directory.#{key}" ], "修改#{label}" ] },
    **Directory::Change::NOTICE_LABELS.to_h { |key, label| [ [ "settings", "directory.#{key}" ], "修改下单人公众号提醒 · #{label}" ] },
    [ "settings", "directory.booking_leads" ] => "修改预约开始前提醒时间",
    [ "settings", "directory.material_lead" ] => "修改补交提醒提前量",
    [ "settings", "directory.accept_minutes" ] => "修改接单时限",
    [ "settings", "directory.payment_minutes" ] => "修改付款时限",
    [ "settings", "directory.reply_minutes" ] => "修改协调答复时限",
    [ "settings", "directory.patient_limit" ] => "修改家庭档案上限",
    [ "settings", "directory.max_days" ] => "修改最远可约天数",
    [ "settings", "directory.area" ] => "修改地区",
    [ "settings", "directory.hospital" ] => "维护院区",
    [ "settings", "directory.default_area_id" ] => "修改默认地区",
    [ "settings", "directory.hospital_enabled" ] => "修改医院列表开关",
    [ "settings", "appearance.update" ] => "修改默认外观",
    [ "settings", "wechat_pay.update" ] => "修改微信支付设置",
    [ "settings", "organization.update" ] => "修改机构资料",
    [ "settings", "contact.update" ] => "修改在线客服",
    [ "settings", "map_settings.update" ] => "修改地图服务设置",
    [ "settings", "personal_appearance.update" ] => "修改个人外观"
  }.freeze

  NOTIFICATION_ACTIONS = Directory::Change::NOTIFICATION_KEYS.map { |key| "directory.#{key}" }.freeze
  DIRECTORY_TARGETS = {
    **NOTIFICATION_ACTIONS.index_with("Setting"),
    "directory.area" => "Area", "directory.hospital" => "Hospital",
    "directory.same_site_minutes" => "Setting", "directory.other_site_minutes" => "Setting",
    "directory.verify_mobile" => "Setting", "directory.payment_minutes" => "Setting", "directory.accept_minutes" => "Setting", "directory.wait_minutes" => "Setting", "directory.complete_hours" => "Setting", "directory.material_minutes" => "Setting", "directory.reply_minutes" => "Setting", "directory.patient_limit" => "Setting", "directory.max_days" => "Setting", "directory.default_area_id" => "Setting", "directory.hospital_enabled" => "Setting"
  }.freeze

  def self.directory_changes
    changes = where(source: "admin", category: "settings", status: "success", actor_type: "Admin",
      [ :action, :target_type ] => DIRECTORY_TARGETS.to_a).where.not(target_id: nil)
    settings = changes.where(target_type: "Setting")
    booking = settings.where.not(action: NOTIFICATION_ACTIONS).where(target_id: Setting.where(key: "booking").select(:id))
    notifications = settings.where(action: NOTIFICATION_ACTIONS, target_id: Setting.where(key: "notifications").select(:id))
    changes.where.not(target_type: "Setting").or(booking).or(notifications)
  end

  def directory_change?
    return false unless source == "admin" && category == "settings" && status == "success" &&
      actor_type == "Admin" && target_id.present? && DIRECTORY_TARGETS.fetch(action, false) == target_type
    return true unless target_type == "Setting"

    Setting.exists?(id: target_id, key: NOTIFICATION_ACTIONS.include?(action) ? "notifications" : "booking")
  end

  def self.operations_visible_to(admin, access: Admins::UserAccess.new(admin), include_memberships: true)
    operations = where(source: "admin", [ :category, :action ] => OPERATION_EVENTS.keys)
      .where.not(category: "settings", action: DIRECTORY_TARGETS.keys)
    business = Points.log_scope(admin, access).or(TakerChange.logs(admin, access))
    if access.read_withdrawals?
      business = business.or(where(category: "withdrawal", source: "user", actor_type: "User", action: Withdrawal::ACTIONS.keys,
        target_type: "Withdrawal", target_id: access.withdrawals.select(:id)).where("actor_id = (SELECT user_id FROM withdrawals WHERE id = logs.target_id)"))
      business = business.or(where(category: "withdrawal", source: "admin", actor_type: "Admin", action: Withdrawal::HANDLING.keys,
        target_type: "Withdrawal", target_id: access.withdrawals.select(:id)))
    end
    if Directory::Change.manage?(access, admin)
      rules = where(category: "settings", source: "admin", actor_type: "Admin", action: [ Appointments::ComplaintRules::ACTION, Appointments::ReviewRules::ACTION ],
        target_type: "Setting", target_id: Setting.where(key: "reviews").select(:id))
      rules = rules.where(actor_id: admin.id) unless access.global_admin?
      business = business.or(rules)
    end
    if CommissionSettings.allowed?(access, admin)
      settings = where(category: "settings", source: "admin", actor_type: "Admin", action: CommissionSettings::ACTION,
        target_type: "Setting", target_id: Setting.where(key: "commission").select(:id))
      business = business.or(access.global_admin? ? settings : settings.where(actor_id: admin.id))
    end
    if access.manage_withdrawals?
      business = business.or(where(category: "settings", source: "admin", actor_type: "Admin", action: Withdrawals::Rules::ACTION,
        target_type: "Setting", target_id: Setting.where(key: "withdrawal").select(:id)))
    end
    business = business.or(Memberships.log_scope(admin, access)) if include_memberships
    business = business.or(Catalog.log_scope(admin, access))
    Marketing::KINDS.each_key { |kind| business = business.or(Marketing.log_scope(kind, admin, access)) } if include_memberships
    if Appointments::Leave.permitted?(access)
      leaves = where(category: "personnel", target_type: "Taker", action: Appointments::Leave::ACTIONS.keys)
      leaves = leaves.where(source: "admin", actor_type: "Admin", actor_id: admin.id) unless access.global_admin?
      business = business.or(leaves)
    end
    if access.read_orders?
      appointments = where(category: "appointment", target_type: "Order", target_id: access.orders.select(:id),
        action: Appointments::Complaint::ACTIONS.keys + Appointments::Compensation::ACTIONS.keys + Appointments::CommissionSettlement::ACTIONS.keys + Appointments::PassReturn::ACTIONS.keys + Appointments::BenefitRequest::ACTIONS.keys + Appointments::ServiceRefund::ACTIONS.keys + Appointments::Cancellation::ACTIONS.keys + Appointments::Coordination::ACTIONS.keys + Appointments::PaymentReceiver::ACTIONS.keys + Appointments::Scheduling::ACTIONS.keys + Appointments::Dispatch::HISTORY.keys + Appointments::Change::ACTIONS.keys + Appointments::Fulfillment::ACTIONS.keys + Appointments::Overtime::ACTIONS.keys + Appointments::Completion::ACTIONS.keys)
      if access.coordinate_orders?
        appointments = appointments.or(where(category: "appointment", target_type: "Order",
          target_id: access.orders.appointments.select(:id), action: Appointments::Reviews::ACTIONS.keys))
      end
      appointments = appointments.where(source: "admin", actor_type: "Admin", actor_id: admin.id) unless access.global_admin?
      financial = Appointments::CommissionRecovery::ACTIONS.keys.excluding("appointment.commission_proposed")
      ordinary = appointments.where.not(action: financial)
      if access.read_commissions?
        original = access.commission_orders.select("orders.id::text")
        ordinary = ordinary.or(appointments.where(action: financial)
          .where("COALESCE(logs.details->>'segment_id', logs.target_id::text) IN (?)", original))
      end
      business = business.or(ordinary)
    end
    if access.global_admin?
      patients = where(source: "user", category: "patients", actor_type: "User", target_type: "Patient",
        action: Patients::Audit::ACTIONS.keys)
      return operations.or(directory_changes).or(business).or(patients)
    end

    personal = operations.where(actor_type: admin.class.name, actor_id: admin.id).or(business)
    return personal unless Directory::Change.manage?(access, admin)

    personal.or(directory_changes)
  end

  validates :source, :category, :action, :status, presence: true
  def readonly? = persisted?

  # 只传变更字段名和安全结果，不接收请求参数或密钥原值。
  def self.record!(action:, category:, actor: nil, target: nil, details: {}, request: nil, source: "admin", status: "success", correlation_id: nil)
    safe_details = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter(details)
    create!(source: source, category: category, action: action, status: status,
      actor_type: actor&.class&.name, actor_id: actor&.id, target_type: target&.class&.name, target_id: target&.id,
      details: safe_details, request_id: request&.request_id, correlation_id: correlation_id || request&.request_id,
      ip_address: request&.remote_ip, user_agent: request&.user_agent&.truncate(2000)) do |log|
      next unless (target.is_a?(Area) || target.is_a?(Hospital)) && log.directory_change?

      # Only persisted directory values belong in private history. Request and SQL logs still filter note.
      { "before" => target.note_before_last_save, "after" => target.note_in_database }.each do |side, note|
        snapshot = log.details[side]
        snapshot["note"] = note if snapshot.is_a?(Hash) && snapshot.key?("note")
      end
    end
  end
end
