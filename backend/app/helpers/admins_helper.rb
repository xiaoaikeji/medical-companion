module AdminsHelper
  LIST_FILTER_LIMIT = 15
  LOG_ACTIONS = Log::OPERATION_EVENTS.to_h { |(_category, action), label| [ action, label ] }.freeze

  def admin_form_actions_class(*classes)
    class_names("btn-list justify-content-center column-gap-4 row-gap-3", *classes)
  end

  def admin_app_origin(name, appid, platform: nil)
    title = [ name, platform, "AppID：#{appid}" ].compact.join(" · ")
    tag.span name, class: "point-origin cursor-help text-decoration-underline underline-offset-2 d-inline-block mw-100 text-truncate align-bottom",
      tabindex: 0, title: title, data: { bs_toggle: "tooltip", bs_placement: "top", bs_trigger: "hover focus click" }
  end

  def admin_action_link(label, url, icon:, classes: nil)
    link_to url, class: class_names("btn text-nowrap", classes) do
      safe_join([ render("layouts/admins/icon", name: icon), label ])
    end
  end

  STATUS_ACTIONS = {
    enable: [ "启用", :check, "success" ], disable: [ "停用", :alert, "warning" ],
    open: [ "开放", :check, "success" ], close: [ "关闭", :alert, "warning" ],
    archive: [ "归档", :archive, "secondary" ], restore: [ "恢复", :rotate, "success" ]
  }.freeze

  def admin_status_button(action, modal: nil, url: nil, params: {})
    label, icon, color = STATUS_ACTIONS.fetch(action)
    classes = "btn btn-sm px-1 px-xxl-2 btn-outline-#{color} text-nowrap"
    content = safe_join([ render("layouts/admins/icon", name: icon), label ])
    return button_to(content, url, method: :patch, params: params, class: classes) if url

    data = { bs_toggle: "modal", bs_target: "##{modal}" } if modal
    button_tag content, type: modal ? "button" : "submit", name: nil, class: classes, data: data
  end

  def admin_category_filter(label, categories, selected)
    # The picker adds an ID to each path. Only disambiguate identical paths in a filter.
    paths = categories.to_h { |title, id| [ id, title.delete_suffix(" · ##{id}") ] }
    counts = paths.values.tally
    choices = paths.to_h { |id, path| [ id, counts[path] > 1 ? "#{path} · ##{id}" : path ] }
    { label: label, key: :category_id, options: choices, selected: selected }
  end

  def admin_list_search(url, label: nil, date_search: false, &block)
    form_with url: url, method: :get, class: "list-search contains-inline d-flex flex-wrap align-items-end w-100 gap-2 gap-xl-1 gap-xxl-2",
      html: { role: "search", aria: { label: label } }, data: (date_search ? { date_search: true } : {}), &block
  end

  def shortcut_navigation
    dashboard = controller_path == "admins/dashboard"
    items = [ [ "首页", admins_root_path, :home, dashboard && (action_name == "index" || user_access.global_admin?) ] ]
    if user_access.coordinate_orders? && !user_access.global_admin?
      items << [ "共享待办", admins_tasks_path, :bell, dashboard && action_name == "tasks" ]
    end
    items << [ "预约订单", admins_orders_path, :calendar, controller_path == "admins/orders" ] if user_access.read_orders?
    items << [ "用户列表", admins_users_path, :users, controller_path.in?(%w[admins/users admins/patients]) ]
    if !user_access.global_admin? && Taker.manage?(current_admin, user_access)
      items << [ "服务人员", admins_takers_path, :user, controller_path == "admins/takers" ]
    end
    if current_admin.view_financial_records?
      items << [ "收款记录", admins_payment_records_path, :wallet, controller_path == "admins/financial_records" && request.path_parameters[:kind] == "payments" ]
    end
    if user_access.global_admin?
      items << [ "应用列表", admins_apps_path, :device_mobile, controller_path == "admins/apps" ]
      items << [ "通知记录", admins_notifications_path, :templates, controller_path == "admins/notifications" ]
    end
    items
  end

  # 设置页签同时供侧栏和页内导航使用。每项为名称、原地址和页面控制器，只列当前账号可打开的页面。
  def business_setting_tabs
    @business_setting_tabs ||= begin
      manage = Directory::Change.manage?(user_access, current_admin)
      tabs = []
      if directory_readable?
        Directory::SettingsForm::SECTIONS.each do |key, (name, _)|
          path = admins_booking_settings_path({ section: (key unless key == "conditions") }.compact)
          tabs << [ name, path, "admins/booking_settings", key ]
        end
      end
      # 超级管理员在公众号的微信模板绑定中维护订单提醒。
      tabs << [ "订单提醒", admins_buyer_notices_path, "admins/buyer_notices" ] if directory_readable? && !user_access.global_admin?
      tabs << [ "评价设置", admins_review_settings_path, "admins/review_settings" ] if manage
      tabs << [ "投诉设置", admins_complaint_settings_path, "admins/complaint_settings" ] if manage
      tabs
    end
  end

  def finance_setting_tabs
    @finance_setting_tabs ||= begin
      tabs = []
      if current_admin.view_financial_records?
        tabs << [ "佣金设置", admins_commission_settings_path, "admins/commission_settings" ] if CommissionSettings.allowed?(user_access, current_admin)
        tabs << [ "提现设置", admins_withdrawal_settings_path, "admins/withdrawal_settings" ] if user_access.manage_withdrawals?
      end
      tabs
    end
  end

  # 页面配置可维护通用范围，外观只属于具体小程序。从通用范围进入外观时须先选定小程序。
  def mini_program_tabs(app: nil, position: nil)
    [
      [ "页面配置", admins_page_links_path({ app_id: app&.id, position: position }.compact), "admins/page_links" ],
      [ "外观设置", admins_mini_program_appearance_path({ app_id: app&.id, choose: ("1" unless app), position: position }.compact), "admins/mini_program_appearances" ]
    ]
  end

  def system_setting_tabs
    [
      [ "机构资料", edit_admins_system_settings_organization_path, "admins/system_settings/organization" ],
      [ "在线客服", edit_admins_system_settings_contact_path, "admins/system_settings/contact" ],
      [ "微信支付", edit_admins_system_settings_wechat_pay_path, "admins/system_settings/wechat_pay" ],
      [ "地图服务", edit_admins_system_settings_map_path, "admins/system_settings/map" ],
      [ "企业微信", edit_admins_system_settings_wecom_notifications_path, "admins/system_settings/wecom_notifications" ],
      [ "存储设置", edit_admins_system_settings_storage_path, "admins/system_settings/storage" ],
      [ "后台外观", edit_admins_system_settings_appearance_path, "admins/system_settings/appearance" ]
    ]
  end

  # 只有一个可用页签，或当前页面不在可用页签内时，不显示页签栏。同一控制器的多个页签用第四项区分。
  def section_tabs(label, tabs, section: nil, **options)
    items = tabs.map { |name, path, controller, key| [ name, path, controller == controller_path && key == section ] }
    return unless items.size > 1 && items.any?(&:last)

    render "admins/shared/settings_tabs", label: label, tabs: items, **options
  end

  def marketing_tabs
    @marketing_tabs ||= begin
      tabs = []
      tabs << [ "#{Points.label}设置", admins_point_settings_path, "admins/point_settings" ] if Points.access(current_admin, user_access).include?(:configure)
      tabs << [ "#{Memberships.label}设置", admins_membership_settings_path, "admins/membership_settings" ] if Memberships.allowed?(current_admin, user_access, :configure)
      Marketing::KINDS.each_key do |kind|
        if Marketing.access(kind, current_admin, user_access).include?(:configure)
          tabs << [ "#{Marketing.label(kind)}设置", admins_marketing_settings_path(kind), ("admins/marketing_settings" if request.path_parameters[:kind] == kind) ]
        end
      end
      tabs
    end
  end

  def marketing_title(kind, records: false)
    configured = Marketing.policy(kind)
    return configured.titles.fetch(records ? :records : :offers) if configured.respond_to?(:titles)

    kind == "coupon" ? (records ? "领券记录" : "发券活动") : (records ? "购卡记录" : "套餐方案")
  end

  def personal_benefit?
    return @owner.present? if controller_path == "admins/benefits"

    controller_path.in?(%w[admins/points admins/memberships]) && !@back&.[]("from")
  end

  # 返回 [名称, 图标, 子项, 是否直接显示]。子项为 [名称, 地址, 归属该入口的控制器]。
  def management_navigation_groups
    availability = controller_path == "admins/availabilities"
    history = "admins/directory_history"
    kind = request.path_parameters[:kind]
    # 从公众号模板绑定进入的订单提醒仍归应用列表。
    template_notices = controller_path == "admins/buyer_notices" && user_access.global_admin? && params[:from_templates].present?
    groups = []

    user_page = controller_path.in?(%w[admins/patients admins/official_account_fans]) || personal_benefit? || (availability && params[:from_user].present?)
    business = []
    business << [ "预约订单", admins_orders_path, "admins/orders" ] if user_access.read_orders?
    business << [ "用户列表", admins_users_path, [ "admins/users", (controller_path if user_page) ].compact ]
    if Taker.manage?(current_admin, user_access)
      business << [ "服务人员", admins_takers_path, [ "admins/takers", "admins/leaves", (controller_path if availability && @origin&.key?(:person)) ].compact ]
    end
    if business_setting_tabs.any?
      pages = business_setting_tabs.map { |tab| tab[2] }
      pages << "admins/buyer_notices" unless template_notices
      pages << history if Directory::Change::SETTING_KEYS.include?(kind)
      business << [ "业务设置", business_setting_tabs.first.second, pages ]
    end
    groups << [ "业务管理", :calendar, business ]

    catalog = []
    if Catalog.access(current_admin, "service", user_access).include?(:read)
      catalog << [ "服务项目", admins_services_path, [ "admins/services", (controller_path if availability && @origin&.key?(:from_service)) ].compact ]
    end
    if Catalog.kinds.keys.any? { |key| Catalog.access(current_admin, key, user_access).include?(:read) }
      catalog << [ "分类管理", admins_categories_path, "admins/categories" ]
    end
    catalog << [ "技能资质", admins_skills_path, "admins/skills" ] if Catalog.access(current_admin, "service", user_access).include?(:read)
    if directory_readable?
      catalog << [ "医院管理", admins_hospitals_path, [ "admins/hospitals", (history if kind == "hospital") ].compact ]
      catalog << [ "地区管理", admins_areas_path, [ "admins/areas", (history if kind == "area") ].compact ]
    end
    groups << [ "服务目录", :package, catalog ]

    if current_admin.view_financial_records?
      finance = [
        [ "收款记录", admins_payment_records_path, ("admins/financial_records" if kind == "payments") ],
        [ "退款记录", admins_refund_records_path, ("admins/financial_records" if kind == "refunds") ]
      ]
      finance << [ "佣金明细", admins_commissions_path, "admins/commissions" ] if user_access.read_commissions?
      finance << [ "提现记录", admins_withdrawals_path, "admins/withdrawals" ] if user_access.read_withdrawals?
      finance << [ "财务设置", finance_setting_tabs.first.second, finance_setting_tabs.map(&:last) ] if finance_setting_tabs.any?
      groups << [ "财务管理", :wallet, finance ]
    end

    items = []
    rights = Points.access(current_admin, user_access)
    if rights.include?(:read)
      items << [ "#{Points.label}账户", admins_point_accounts_path, "admins/point_accounts" ] if rights.include?(:accounts)
      items << [ "#{Points.label}流水", admins_point_flows_path, "admins/point_flows" ] if rights.include?(:flows)
      if controller_path == "admins/points" && !personal_benefit?
        origin = @back&.[]("from") == "flows" ? "admins/point_flows" : "admins/point_accounts"
        item = items.find { |row| row.last == origin }
        item[2] = [ origin, controller_path ] if item
      end
    end
    if Memberships.allowed?(current_admin, user_access, :levels)
      items << [ "#{Memberships.label}等级", admins_membership_levels_path, "admins/membership_levels" ]
    end
    if (%i[read roster] - Memberships.access(current_admin, user_access)).empty?
      items << [ "#{Memberships.label}名单", admins_membership_roster_path, [ "admins/membership_rosters", ("admins/memberships" unless personal_benefit?) ].compact ]
    end
    Marketing::KINDS.each_key do |key|
      rights = Marketing.access(key, current_admin, user_access)
      current = kind == key && !personal_benefit?
      items << [ marketing_title(key), admins_offers_path(key), ("admins/marketing_offers" if current) ] if rights.include?(:offers)
      items << [ marketing_title(key, records: true), admins_benefits_path(key), ("admins/benefits" if current) ] if rights.include?(:records)
    end
    items << [ "营销设置", marketing_tabs.first.second, marketing_tabs.map(&:last) ] if marketing_tabs.any?
    groups << [ "营销管理", :wallet, items ]

    if user_access.global_admin?
      groups << [ "应用管理", :device_mobile, [
        [ "应用列表", admins_apps_path, [ "admins/apps", "admins/plugins", "admins/app_plugins", "admins/wechat_qrcodes", "admins/template_messages",
          (controller_path if template_notices) ].compact ],
        [ "公众号菜单", admins_official_account_menus_path, "admins/official_account_menus" ],
        [ "公众号回复", admins_reply_contents_path, %w[admins/reply_contents admins/reply_rules] ],
        [ "小程序设置", mini_program_tabs.first.second, mini_program_tabs.map(&:last) ],
        [ "用户共享", edit_admins_user_sharing_path, "admins/user_sharing" ]
      ] ]
      groups << [ "运营管理", :templates, [
        [ "渠道二维码", admins_channel_qrcodes_path, "admins/channel_qrcodes" ],
        [ "通用海报", admins_posters_path, %w[admins/posters admins/poster_codes] ],
        [ "通知记录", admins_notifications_path, %w[admins/notifications admins/wechat_notifications] ],
        [ "群通知模板", admins_group_notices_path, "admins/group_notices" ]
      ] ]
    end

    system_pages = []
    if user_access.global_admin?
      system_pages << [ "后台账号", admins_administrators_path, "admins/administrators" ]
      system_pages << [ "后台任务", admins_background_jobs_path, "admins/background_jobs" ]
    end
    system_pages << [ "操作日志", admins_operation_logs_path, "admins/operation_logs" ]
    if user_access.global_admin?
      system_pages << [ "系统记录", admins_system_logs_path, "admins/system_logs" ]
      system_pages << [ "系统设置", system_setting_tabs.first.second, system_setting_tabs.map(&:last) ]
    end
    # 只有操作日志时直接显示该链接。
    groups << (system_pages.one? ? [ "操作日志", :history, system_pages, true ] : [ "系统管理", :settings, system_pages ])
    groups.reject { |_, _, children| children.empty? }
  end

  def mini_program_scope_options(apps, shared: false)
    options = shared ? { nil => "通用配置" } : {}
    names = (options.values + apps.map(&:display_name)).tally
    apps.each do |app|
      name = app.display_name
      options[app.id] = names.fetch(name) > 1 ? "#{name} · #{app.appid}" : name
    end
    options
  end

  def admin_appearance
    @admin_appearance ||= AppearanceSettings.new(admin: current_admin)
  end

  def admin_theme_attributes
    admin_appearance.values.filter_map do |key, value|
      [ "data-bs-#{key.dasherize}", value ] unless value == AppearanceSettings::TABLER_DEFAULTS.fetch(key)
    end.to_h
  end

  def admin_field_class(record, field, base = "form-control")
    class_names(base, "is-invalid" => record.errors[field].any?)
  end

  def admin_thumbnail_image_class(variant, size, fit)
    case variant
    when :banner then "home-banner-preview img-fluid d-block rounded"
    when :tile then class_names("w-100 h-100 rounded border", ("bg-body-tertiary" if fit == "object-contain"), fit)
    else class_names("avatar rounded", size, fit)
    end
  end

  def admin_field_errors(record, field)
    return if record.errors[field].empty?
    admin_field_error(record.errors[field].join("，"), id: "#{field}-error")
  end

  def admin_field_error(message, id:)
    tag.div(message, class: "invalid-feedback d-block", id: id) if message
  end

  def log_action_options
    actions = LOG_ACTIONS.merge(Memberships.log_actions(current_admin, user_access))
    if user_access.read_orders?
      labels = Appointments::Coordination::ACTIONS.merge(Appointments::Compensation::ACTIONS, Appointments::CommissionSettlement::ACTIONS, Appointments::PassReturn::ACTIONS, Appointments::BenefitRequest::ACTIONS, Appointments::ServiceRefund::ACTIONS, Appointments::Cancellation::ACTIONS, Appointments::PaymentReceiver::ACTIONS, Appointments::Scheduling::ACTIONS, Appointments::Dispatch::HISTORY, Appointments::Change::ACTIONS, Appointments::Fulfillment::ACTIONS, Appointments::Overtime::ACTIONS, Appointments::Completion::ACTIONS)
      recovery_actions = []
      recovery_actions += %w[appointment.commission_approved appointment.commission_rejected] if user_access.approve_recovery?
      recovery_actions << "appointment.commission_corrected" if user_access.correct_recovery?
      actions.merge!(user_access.global_admin? ? labels : labels.slice(*Appointments::Compensation::ACTIONS.keys.excluding("appointment.compensation_requested"), "appointment.commission_review",
        "appointment.commission_proposed", *recovery_actions, *Appointments::PassReturn::ACTIONS.keys.excluding("appointment.pass_return_requested"), *Appointments::BenefitRequest::ACTIONS.keys.excluding("appointment.benefit_requested"), "appointment.proposed", "appointment.unable", "appointment.time_set",
        "appointment.cancel_reviewed", "appointment.refund_approved", "appointment.refund_reapplied", "appointment.refund_benefits", "appointment.invited", "appointment.withdrawn", "appointment.checklist", "appointment.change_proposed",
        "appointment.change_closed", "appointment.exit_approved", "appointment.exit_rejected", "appointment.refund_review", "appointment.handover", *Appointments::Fulfillment::STAFF.keys, *Appointments::Overtime::REVIEWS, *Appointments::Completion::STAFF.keys))
      if Appointments::Leave.permitted?(user_access)
        leaves = Appointments::Leave::ACTIONS
        actions.merge!(user_access.global_admin? ? leaves : leaves.except("taker.leave_requested", "taker.leave_withdrawn"))
      end
    end
    actions.merge!(Withdrawal::ACTIONS).merge!(Withdrawal::HANDLING) if user_access.read_withdrawals?
    if user_access.coordinate_orders?
      reviews = Appointments::Reviews::ACTIONS
      actions.merge!(user_access.global_admin? ? reviews : reviews.except("appointment.review_added", "appointment.review_changed",
        "appointment.review_checked", "appointment.review_late", "appointment.review_low", "appointment.review_appealed"))
      events = Appointments::Complaint::ACTIONS
      actions.merge!(user_access.global_admin? ? events : events.except("appointment.complaint_submitted", "appointment.complaint_withdrawn"))
    end
    actions[Appointments::ReviewRules::ACTION] = "修改评价设置" if Directory::Change.manage?(user_access, current_admin)
    actions[Appointments::ComplaintRules::ACTION] = "修改投诉时限" if Directory::Change.manage?(user_access, current_admin)
    actions[CommissionSettings::ACTION] = "修改佣金设置" if CommissionSettings.allowed?(user_access, current_admin)
    actions[Withdrawals::Rules::ACTION] = "修改提现设置" if user_access.manage_withdrawals?
    actions.merge!(Patients::Audit::ACTIONS) if user_access.global_admin?
    actions.merge!(TakerChange::ACTIONS) if Taker.manage?(current_admin, user_access)
    actions["skill.save"] = "维护技能资质" if Catalog.access(current_admin, "service", user_access).include?(:manage)
    actions["service.save"] = "维护服务项目" if Catalog.access(current_admin, "service", user_access).include?(:manage)
    actions["category.save"] = "维护分类" if Catalog.kinds.keys.any? { |kind| Catalog.access(current_admin, kind, user_access).intersect?(%i[own_logs all_logs]) }
    Marketing::KINDS.each_key do |kind|
      next unless Marketing.access(kind, current_admin, user_access).intersect?(%i[own_logs all_logs])
      Marketing::ACTIONS.each { |key, action| actions["#{kind}.#{key}"] = "#{action}#{Marketing.label(kind)}" }
    end
    return actions unless Points.enabled? && Points.access(current_admin, user_access).intersect?(%i[own_logs all_logs])

    actions.merge("points.adjust" => "调整#{Points.label}", "points.configure" => "修改#{Points.label}设置")
  end

  def log_action_name(action) = log_action_options.fetch(action, action)

  # Size the column for the longest visible ID, independent of truncated text cells.
  def admin_list_id(id)
    width = case id.to_s.size
    when 1..5 then nil
    when 6..9 then "list-id-wide"
    when 10..12 then "list-id-long"
    else "list-id-bigint"
    end
    tag.td "##{id}", class: class_names("text-secondary px-2 text-nowrap", width)
  end

  def admin_list_time(time, fallback: "—")
    time ? l(time, format: "%Y-%m-%d %H:%M") : fallback
  end

  def operation_log_actor(log, actor)
    return "系统" if log.source == "system" && log.actor_id.nil?

    actor&.display_name || log_subject_label(log.actor_type, log.actor_id)
  end

  def operation_log_source(log)
    { "user" => "用户操作", "system" => "系统自动处理", "admin" => "后台管理" }.fetch(log.source, "—")
  end

  def log_subject_label(type, id)
    type = { "Withdrawal" => "提现单", "GroupNoticeTemplate" => "群通知模板", "Notification" => "通知记录", "Admin" => "管理员", "User" => "用户账号", "App" => "应用",
      "Poster" => "海报", "Link" => "页面配置", "Setting" => "配置", "Category" => "分类", "Patient" => "家庭档案", "Order" => "预约订单", "Taker" => "服务人员", "MarketingOffer" => "营销方案" }.fetch(type, nil)
    [ type.presence, ("##{id}" if id) ].compact.join(" ").presence || "—"
  end

  def withdrawal_badge(row)
    color = { 0 => "blue", 1 => "azure", 5 => "orange", 2 => "green", 3 => "secondary", 4 => "red", 6 => "secondary" }.fetch(row.status)
    tag.span(Withdrawal::STATES.fetch(row.status), class: "badge bg-#{color}-lt")
  end

  def app_status_badge(status)
    color = { "active" => "success", "auditing" => "warning", "disabled" => "secondary" }.fetch(status)
    tag.span(App::STATUSES.fetch(status), class: "badge bg-#{color}-lt")
  end

  def interval_skip_reasons(log)
    replies = log.details["replies"] if log.details.is_a?(Hash)
    return [ "已跳过回复" ] unless replies.is_a?(Array) && replies.any?
    replies.map do |reply|
      reason = reply["reason"] if reply.is_a?(Hash)
      next reason if reason == "本次互动已匹配同一回复组"
      minutes = reason.to_s[/\A同一粉丝在 ([1-9]\d{0,4}) 分钟发送间隔内已触发此回复\z/, 1]
      minutes && minutes.to_i <= Notifications::SendInterval::MAX_MINUTES ? "同一粉丝在 #{minutes} 分钟发送间隔内已触发此回复" : "已跳过回复"
    end
  end

  def notification_event_label(event)
    Notifications::EventCatalog.definitions.dig(event, "label") || WechatNotificationEvent::LABELS[event] || {
      "official_account.keyword" => "关键词回复",
      "official_account.subscribe" => "关注回复",
      "official_account.scan" => "扫码回复",
      "official_account.click" => "菜单回复"
    }.fetch(event, "其他事件")
  end

  def notification_status_badge(status, label = Notification::STATES.fetch(status))
    color = { "pending" => "secondary", "sending" => "info", "sent" => "success", "failed" => "danger",
      "unknown" => "warning", "skipped" => "secondary", "partially_skipped" => "secondary" }.fetch(status)
    tag.span(label, class: "badge bg-#{color}-lt")
  end

  def configuration_source(source)
    case source
    when "系统配置", "加密数据库" then [ source, "success" ]
    when "环境变量" then [ "ENV", "success" ]
    when "Rails credentials" then [ "credentials", "success" ]
    when "默认本地", "系统默认" then [ "默认", "secondary" ]
    when "按地域生成" then [ source, "secondary" ]
    when "系统配置（解密失败）" then [ "解密失败", "danger" ]
    when "部署配置无效" then [ source, "danger" ]
    else [ "未配置", "danger" ]
    end
  end

  def configuration_placeholder(source, example:)
    label, color = configuration_source(source)
    return "已配置（#{label}），留空保留" if color == "success"
    return "解密失败，请重新填写或清除" if label == "解密失败"
    example
  end
end
