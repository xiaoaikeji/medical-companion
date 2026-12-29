class OperationLogDetails
  Projection = Data.define(:rows, :omitted)
  ID = 1..(2**63 - 1)
  INTEGER = (-2**31)...(2**31)
  COUNT = 0...2**31
  WECHAT_APPID = /\Awx[0-9a-f]{16}\z/i
  VERSION = /\A[0-9]{1,6}(?:\.[0-9]{1,6}){1,3}\z/

  ADMIN = { "fields" => %w[username name role enabled password], "reason" => %w[账号校验失败 数据库写入失败] }.freeze
  APP = { "fields" => %w[provider app_type appid nickname memo status wechat_original_id appsecret callback_token callback_encoding_aes_key 订单通知公众号],
    "reason" => :app_reason }.freeze
  APPEARANCE = { "fields" => AppearanceSettings::OPTIONS.keys,
    "reason" => [ "外观已发生变化，请刷新页面后重试", "外观选项无效", "外观未保存，数据库写入失败，请重试" ] }.freeze
  LINK = { "app_id" => ID, "position" => Link::POSITIONS.keys, "reason" => [ "保存失败", "状态未能保存，请重试" ] }.freeze
  LINK_EDIT = LINK.merge("fields" => %w[app app_id position name link_type status sort_order url params image target_appid]).freeze
  LINK_STATUS = LINK.merge("fields" => %w[status], "status_value" => Link::STATUSES.keys).freeze
  PLUGIN = { "plugin_appid" => WECHAT_APPID }.freeze
  PLUGIN_VERSION = PLUGIN.merge("version" => VERSION).freeze
  MEDIA = { "kind" => %w[image voice video], "code" => INTEGER }.freeze
  OPEN_PLATFORM = { "operation_id" => ID, "open_appid" => WECHAT_APPID, "previous_open_appid" => WECHAT_APPID }.freeze

  # Legacy details are presentation input. A known key does not make its value safe.
  RULES = {
    "admin.create" => ADMIN, "admin.update" => ADMIN,
    "admin.password" => ADMIN.merge("fields" => %w[password]),
    "app.create" => APP, "app.update" => APP,
    "app.destroy" => { "reason" => AppConfiguration::DELETE_AUDIT_REASONS },
    "app.user_sharing" => { "fields" => %w[unionid_app_groups] },
    "appearance.update" => APPEARANCE, "personal_appearance.update" => APPEARANCE,
    "storage_settings.update" => { "fields" => StorageSettings::FIELDS.keys, "reason" => %w[配置版本冲突 配置校验失败 数据库写入失败] },
    "storage_settings.refresh" => { "reason" => [ "配置已保存，存储客户端刷新失败" ] },
    "organization.update" => { "fields" => OrganizationProfile::FIELDS + %w[image], "reason" => [ OrganizationProfile::FAILURE, OrganizationProfile::INVALID_LOCATION ] },
    "contact.update" => { "fields" => ContactSettings::FIELDS },
    "map_settings.update" => { "fields" => MapSettings::FIELDS.keys },
    "wechat_pay.update" => { "fields" => WechatPaySettings::LABELS.keys },
    "link.create" => LINK_EDIT, "link.update" => LINK_EDIT, "link.destroy" => LINK,
    "link.enable" => LINK_STATUS, "link.disable" => LINK_STATUS,
    "link.reorder" => LINK.merge("fields" => %w[sort_order], "sort_order" => INTEGER),
    "poster.save" => { "fields" => Poster::FIELDS.map(&:to_s) + %w[id image_width image_height] },
    "poster.delete" => { "reason" => %w[海报删除失败] },
    "notification.group_create" => { "fields" => %w[name enabled messages event] },
    "notification.group_update" => { "fields" => %w[name enabled messages event] },
    "notification.group_enable" => { "reason" => [ "模板启用失败" ] },
    "notification.group_disable" => { "reason" => [ "模板停用失败" ] },
    "notification.retry" => { "message_ids" => :count, "reason" => [ "只能补发已明确失败的消息", "该通知正在发送，请稍后查看结果" ] },
    "notification.reply_save" => { "fields" => %w[name messages variables_version send_interval qrcodes] },
    "notification.rules_save" => { "fields" => %w[rules_save] },
    "notification.code_bind" => { "fields" => %w[code_bind] },
    "notification.template_bind" => { "fields" => %w[template_bind] },
    "notification.template_unbind" => { "fields" => %w[template_unbind] },
    "wechat.notification_settings" => {
      "fields" => %w[webhook_key same_robot],
      "reason" => [
        "配置已变化，请刷新后再保存", "机器人 Key 格式无效", "请重新填写机器人 Key 或清除系统配置",
        "请填写有效的机器人 Key 或完整 Webhook 地址", "新 Key 已登记在其他通知群",
        "生效的机器人 Key 已轮换，请填写当前 Key 或更新部署配置", "通知类型无效", "通知设置未保存，请核对部署配置"
      ]
    },
    "wechat.fan_sync" => { "sync_id" => ID },
    "wechat.fan_user_merge" => { "merged_user_id" => ID, "reattached_user_app_ids" => :ids, "reason" => %w[historical_duplicate mini_program_login_backfill official_account_backfill] },
    "wechat.channel_qrcode_create" => { "channel_id" => ID },
    "wechat.menu_publish" => { "count" => COUNT, "code" => INTEGER },
    "wechat.menu_pull" => { "count" => COUNT, "code" => INTEGER, "result" => %w[mismatch] },
    "wechat.menu_media" => MEDIA, "wechat.reply_card_cover_upload" => MEDIA,
    "wechat.plugin_apply" => PLUGIN, "wechat.plugin_unbind" => PLUGIN,
    "wechat.plugin_update" => PLUGIN_VERSION, "wechat.plugin_verify" => PLUGIN_VERSION,
    "wechat.open_platform_create" => OPEN_PLATFORM, "wechat.open_platform_bind" => OPEN_PLATFORM,
    "wechat.open_platform_unbind" => OPEN_PLATFORM, "wechat.open_platform_sync" => OPEN_PLATFORM
  }.freeze

  LABELS = {
    "fields" => "变更字段", "reason" => "原因", "app_id" => "应用编号", "position" => "展示位置",
    "status_value" => "设置状态", "sort_order" => "排序", "message_ids" => "补发条目数", "event" => "通知事件",
    "sync_id" => "同步任务编号", "merged_user_id" => "已归并粉丝用户编号", "reattached_user_app_ids" => "保留应用身份编号", "channel_id" => "渠道编号", "count" => "菜单项数量", "code" => "微信错误码",
    "result" => "核对结果", "kind" => "素材类型", "plugin_appid" => "插件 AppID", "version" => "插件版本",
    "outcome" => "核实结果", "remote_status" => "微信状态", "operation_id" => "操作编号",
    "open_appid" => "开放平台 AppID", "previous_open_appid" => "原开放平台 AppID"
  }.freeze

  # A historical label must never fall back to the current hospital.
  def self.campus(log)
    return unless log.action == "directory.hospital" && log.details.is_a?(Hash)

    snapshot = log.details["after"]
    name = snapshot["campus"] if snapshot.is_a?(Hash)
    name if name.is_a?(String) && name.present? && name.length <= 200
  end

  def self.subsidy(log)
    estimate = log.details["subsidy"]
    return {} unless estimate.is_a?(Hash) && estimate["estimates"].is_a?(Array)

    { "补贴确认" => "已确认，涉及 #{estimate["estimates"].size} 种成交情况" }
  end

  def self.for(log)
    if log.category == "withdrawal" && (Withdrawal::ACTIONS.key?(log.action) || Withdrawal::HANDLING.key?(log.action))
      data = log.details
      fields = {}
      fields["提现单号"] = data["number"] if data["number"].is_a?(String) && Payments::NUMBER.match?(data["number"])
      fields["申请金额"] = Yuan.format(data["amount_cents"]) if data["amount_cents"].is_a?(Integer)
      fields["资金记录 ID"] = data["fund_id"] if data["fund_id"].is_a?(Integer)
      fields["实转金额"] = Yuan.format(data["net_cents"]) if data["net_cents"].is_a?(Integer)
      fields["办理前"] = Withdrawal::STATES[data["before"]] if Withdrawal::STATES.key?(data["before"])
      fields["办理后"] = Withdrawal::STATES[data["after"]] if Withdrawal::STATES.key?(data["after"])
      return Projection.new(fields, false)
    end
    if log.category == "settings" && log.action == CommissionSettings::ACTION
      rows = {}
      CommissionSettings::FIELDS.each do |key, name|
        values = %w[before after].map { |side| log.details.dig(side, name) }
        next if values.first == values.last
        rows[CommissionSettings::LABELS.fetch(key)] = values.map do |v|
          v.is_a?(Integer) ? "#{CommissionSettings.display(key, v)}#{CommissionSettings::UNITS.fetch(key, ' 元')}" : "未设置"
        end.join(" → ")
      end
      rows["补贴原因"] = log.details.dig("subsidy", "reason") if log.details["subsidy"].is_a?(Hash)
      return Projection.new(rows.merge(subsidy(log)), false)
    end
    if log.category == "settings" && log.action == Withdrawals::Rules::ACTION
      fields = {}
      { "修改前" => "before", "修改后" => "after" }.each do |name, key|
        rule = log.details[key]
        next unless rule.is_a?(Hash) && rule["channels"].is_a?(Hash) && Withdrawals::Rules::DEFAULTS.keys.all? { |k| rule[k].is_a?(Integer) }
        channels = Withdrawals::Rules::CHANNELS.map do |code, title|
          entry = rule["channels"][code]
          next unless entry.is_a?(Hash) && entry["required"].is_a?(Array)
          names = Withdrawals::Rules::FIELDS.values_at(*entry["required"]).compact
          "#{title}#{entry['enabled'] ? '开启' : '关闭'}（#{names.join('、')}）"
        end
        fields[name] = "最低 #{Yuan.format(rule['min_cents'])} · 每日 #{rule['daily_limit']} 次 · 手续费 #{Yuan.format(rule['fee_cents'])} · #{channels.compact.join('、')}"
      end
      amounts = %w[before after].map { |side| log.details[side]["compensation_cents"] if log.details[side].is_a?(Hash) }
      if amounts.first != amounts.last && amounts.compact.all? { |value| value.is_a?(Integer) && value >= 0 }
        fields["补偿参考金额"] = amounts.map { |value| value.nil? ? "未设置" : Yuan.format(value) }.join(" → ")
      end
      return Projection.new(fields, false)
    end
    if log.category == "appointment" && Appointments::PassReturn::ACTIONS.key?(log.action)
      data = log.details
      fields = { "办理结果" => Appointments::PassReturn::STATES[data["status"]] }
      fields["原订单编号"] = data["order_no"] if data["order_no"].is_a?(String) && BusinessNumber::FORMAT.match?(data["order_no"])
      fields["退次申请编号"] = data["number"] if data["number"].is_a?(String) && Appointments::PassReturn::NUMBER.match?(data["number"])
      return Projection.new(fields.compact, false)
    end
    if log.category == "appointment" && Appointments::BenefitRequest::ACTIONS.key?(log.action)
      data = log.details
      fields = { "办理结果" => Appointments::BenefitRequest::STATES[data["status"]],
        "返券结果" => Appointments::RefundReview::COUPONS[data["coupon"]] }
      fields["原订单编号"] = data["order_no"] if data["order_no"].is_a?(String) && BusinessNumber::FORMAT.match?(data["order_no"])
      fields["权益申请编号"] = data["number"] if data["number"].is_a?(String) && Appointments::BenefitRequest::NUMBER.match?(data["number"])
      fields["实际返分"] = data["credited"] if data["credited"].is_a?(Integer)
      return Projection.new(fields.compact, false)
    end
    if log.category == "appointment" && Appointments::ServiceRefund::ACTIONS.key?(log.action)
      data = log.details
      result = { "appointment.service_approved" => "核准待出款", "appointment.service_rejected" => "已驳回，释放本笔占用" }
      fields = { "办理结果" => result.fetch(log.action, "服务售后待人工审核"), "试算依据" => Appointments::ServiceRefund::BASIS[data["basis"]] }
      fields["原订单编号"] = data["order_no"] if data["order_no"].is_a?(String) && BusinessNumber::FORMAT.match?(data["order_no"])
      fields["退款单号"] = data["refund_no"] if data["refund_no"].is_a?(String) && Payments::NUMBER.match?(data["refund_no"])
      fields["申请金额"] = data["requested_cents"].is_a?(Integer) ? Yuan.format(data["requested_cents"]) : "未填写"
      fields["本笔占用"] = Yuan.format(data["amount_cents"]) if data["amount_cents"].is_a?(Integer)
      if log.action == "appointment.service_approved"
        fields["核准金额"] = fields["本笔占用"]
        fields["办理方式"] = data["adjusted"] ? "人工定额或调整" : "按建议核准"
      end
      fields["试算金额"] = Yuan.format(data["suggested_cents"]) if data["suggested_cents"].is_a?(Integer)
      return Projection.new(fields.compact, false)
    end
    if log.category == "appointment" && Appointments::Reviews::ACTIONS.key?(log.action)
      fields = { "评价编号" => Directory.id(log.details["review_id"]),
        "评价方向" => Review::DIRECTIONS[log.details["direction"]] }
      no = log.details["appeal_no"]
      fields["申诉编号"] = no if no.is_a?(String) && BusinessNumber::FORMAT.match?(no)
      if log.action == "appointment.review_late"
        fields["处理结果"] = "评价已修改，本次检测结果未采用"
      end
      return Projection.new(fields.compact, false)
    end
    if log.category == "settings" && log.action == Appointments::ReviewRules::ACTION
      fields = { "操作" => "修改评价设置" }
      { "before" => "修改前", "after" => "修改后" }.each do |key, label|
        rules = log.details[key]
        next unless rules.is_a?(Hash) && Appointments::ReviewRules::DEFAULTS.keys.all? { |k| rules[k].is_a?(Integer) }
        fields[label] = "首评 #{rules['submit_days']} 天，修改 #{rules['edit_hours']} 小时，差评提醒至 #{rules['low_stars']} 星"
      end
      return Projection.new(fields, false)
    end
    if log.category == "settings" && log.action == Appointments::ComplaintRules::ACTION
      fields = { "操作" => "修改投诉时限" }
      { "before" => "修改前", "after" => "修改后" }.each do |key, label|
        rules = log.details[key]
        next unless rules.is_a?(Hash) && Appointments::ComplaintRules::DEFAULTS.keys.all? { |k| rules[k].is_a?(Integer) }
        fields[label] = "首次回应 #{rules['respond_hours']} 小时，反馈 #{rules['resolve_hours']} 小时"
      end
      return Projection.new(fields, false)
    end
    if log.category == "appointment" && Appointments::Complaint::ACTIONS.key?(log.action)
      fields = { "操作" => Appointments::Complaint::ACTIONS.fetch(log.action) }
      { "order_no" => "原订单编号", "complaint_no" => "投诉编号" }.each do |key, label|
        value = log.details[key]
        fields[label] = value if value.is_a?(String) && BusinessNumber::FORMAT.match?(value)
      end
      return Projection.new(fields, false)
    end
    if log.category == "appointment" && Appointments::Compensation::ACTIONS.key?(log.action)
      data = log.details
      fields = { "操作" => Appointments::Compensation::ACTIONS.fetch(log.action) }
      fields["原订单编号"] = data["order_no"] if data["order_no"].is_a?(String) && BusinessNumber::FORMAT.match?(data["order_no"])
      if log.action == "appointment.compensation_approved" && data["amount_cents"].is_a?(Integer)
        fields["核准到账"] = Yuan.format(data["amount_cents"])
      end
      return Projection.new(fields, false)
    end
    if log.category == "appointment" && Appointments::CommissionSettlement::ACTIONS.key?(log.action)
      data = log.details
      fields = { "办理结果" => Appointments::CommissionSettlement::ACTIONS.fetch(log.action),
        "复核方式" => Appointments::CommissionReview::DECISIONS[data["decision"]] }
      { "order_no" => "原订单编号", "number" => "补款单号" }.each do |key, label|
        fields[label] = data[key] if data[key].is_a?(String) && BusinessNumber::FORMAT.match?(data[key])
      end
      fields["原应得"] = Yuan.format(data["before_cents"]) if data["before_cents"].is_a?(Integer)
      amount_label = { "appointment.commission_proposed" => "拟新增追回", "appointment.commission_approved" => "新增核准",
        "appointment.commission_debited" => "本次扣回", "appointment.commission_corrected" => "冲正退回" }[log.action]
      fields[amount_label || (data["fund_id"] ? "到账金额" : "复核后应得")] = Yuan.format(data["amount_cents"]) if data["amount_cents"].is_a?(Integer)
      fields["原扣款 ID"] = data["debit_id"] if data["debit_id"].is_a?(Integer)
      fields["资金记录 ID"] = data["fund_id"] if data["fund_id"].is_a?(Integer)
      return Projection.new(fields.compact, false)
    end
    if log.category == "appointment" && Appointments::Completion::ACTIONS.key?(log.action)
      fields = { "办理结果" => Appointments::Completion::ACTIONS.fetch(log.action) }
      number = log.details["order_no"]
      fields["原订单编号"] = number if number.is_a?(String) && BusinessNumber::FORMAT.match?(number)
      return Projection.new(fields, false)
    end
    if log.category == "appointment" && Appointments::Overtime::ACTIONS.key?(log.action)
      data = log.details
      fields = { "办理结果" => Appointments::Overtime::ACTIONS.fetch(log.action) }
      { "order_no" => "原订单编号", "number" => "补款单号" }.each do |key, label|
        fields[label] = data[key] if data[key].is_a?(String) && BusinessNumber::FORMAT.match?(data[key])
      end
      if data["refund_no"].is_a?(String) && Payments::NUMBER.match?(data["refund_no"])
        fields["退款单号"] = data["refund_no"]
        fields["申请金额"] = data["requested_cents"].is_a?(Integer) ? Yuan.format(data["requested_cents"]) : "未填写"
        fields["申请时建议"] = Yuan.format(data["suggested_cents"]) if data["suggested_cents"].is_a?(Integer)
        closed = Appointments::RefundBalance::TERMINAL.include?(data["step"])
        fields[closed ? "本笔金额" : "本笔占用"] = Yuan.format(data["amount_cents"]) if data["amount_cents"].is_a?(Integer)
        fields["实退现金"] = Yuan.format(data["cash"]) if data["cash"].is_a?(Integer)
        fields["核账提示"] = Appointments::RefundReceipt::ISSUES[data["issue"]] if data["issue"]
        fields["佣金复核"] = "待复核" if data["differences"]&.include?("commission")
      end
      fields["加时时长"] = "#{data['minutes']} 分钟" if data["minutes"].is_a?(Integer)
      fields["本段应付"] = Yuan.format(data["cents"]) if data["cents"].is_a?(Integer) && data["cents"] >= 0
      return Projection.new(fields, false)
    end
    if log.category == "appointment" && Appointments::Cancellation::ACTIONS.key?(log.action)
      data = log.details
      fields = { "办理结果" => Appointments::Cancellation::ACTIONS.fetch(log.action),
        "取消原因" => Appointments::Cancellation::LABELS[data["reason"]],
        "责任" => Appointments::Cancellation::PARTIES[data["party"]],
        "退款跟进" => Appointments::CancellationRefund::REASONS[data["route"]] }
      if data["kind"] == "service"
        fields["退款类型"] = "服务售后"
        fields["退款单号"] = data["refund_no"] if data["refund_no"].is_a?(String) && Payments::NUMBER.match?(data["refund_no"])
      end
      if log.action.in?(%w[appointment.refund_pending appointment.refund_sent appointment.refund_failed appointment.refund_checked appointment.refund_succeeded])
        fields["退款金额"] = Yuan.format(data["cents"]) if data["cents"].is_a?(Integer)
        fields["核账提示"] = Appointments::RefundReceipt::ISSUES[data["issue"]]
        fields["权益待办"] = Array(data["benefits"]).filter_map { |key| Appointments::RefundRestoration::LABELS[key] }.join("，").presence
      end
      if log.action == "appointment.refund_approved"
        fields["核准金额"] = Yuan.format(data["cents"]) if data["cents"].is_a?(Integer) && data["cents"].positive?
        fields["核准方式"] = data["adjusted"] ? "调整后确认" : "按建议确认"
      end
      fields["订单编号"] = data["order_no"] if data["order_no"].is_a?(String) && BusinessNumber::FORMAT.match?(data["order_no"])
      return Projection.new(fields.compact, false)
    end
    if log.category == "appointment" && Appointments::Fulfillment::ACTIONS.key?(log.action)
      data = log.details
      rows = {}
      { "order_no" => "订单编号", "attempt_no" => "派单编号" }.each do |key, label|
        rows[label] = data[key] if data[key].is_a?(String) && BusinessNumber::FORMAT.match?(data[key])
      end
      rows["服务人员"] = "##{Directory.id(data["taker_id"])}" if Directory.id(data["taker_id"])
      rows["迟到"] = "#{data["late_minutes"]} 分钟" if data["late_minutes"].is_a?(Integer)
      rows["办理结果"] = Appointments::Fulfillment::ACTIONS[log.action]
      return Projection.new(rows, false)
    end
    if (log.category == "appointment" && Appointments::Change::ACTIONS.key?(log.action)) ||
        (log.category == "personnel" && Appointments::Leave::ACTIONS.key?(log.action))
      data = log.details
      rows = {}
      { "order_no" => "订单编号", "no" => "请假编号", "attempt_no" => "派单编号" }.each do |key, label|
        rows[label] = data[key] if data[key].is_a?(String) && BusinessNumber::FORMAT.match?(data[key])
      end
      { "from_id" => "原人员", "to_id" => "方案人员", "order_id" => "关联订单 ID" }.each do |key, label|
        rows[label] = "##{Directory.id(data[key])}" if Directory.id(data[key])
      end
      { "from_at" => "原预约时间", "to_at" => "方案时间", "start_at" => "请假开始", "end_at" => "请假结束" }.each do |key, label|
        rows[label] = Time.zone.iso8601(data[key]).strftime("%Y-%m-%d %H:%M") if data[key].is_a?(String)
      rescue ArgumentError
        next
      end
      rows["变更前"] = Appointments::Change::STATES[data["before"]]
      rows["变更后"] = Appointments::Change::STATES[data["after"]]
      rows["处理结果"] = Appointments::Leave::OPERATIONS[data["result"]] || Appointments::Leave::STATES[data["status"]]
      return Projection.new(rows.compact, false)
    end
    if log.category == "appointment" && Appointments::Dispatch::HISTORY.key?(log.action)
      data = log.details
      rows = {}
      { "order_no" => "订单编号", "attempt_no" => "派单编号" }.each do |key, label|
        rows[label] = data[key] if data[key].is_a?(String) && BusinessNumber::FORMAT.match?(data[key])
      end
      id = Directory.id(data["taker_id"])
      rows["被邀人员"] = "##{id}" if id
      if log.action == "appointment.checklist"
        { "previous" => "调整前", "current" => "调整后" }.each do |key, label|
          list = data[key]
          next unless list.is_a?(Hash) && Patients::OrderAccess.types?(list["required_documents"]) &&
            Patients::OrderAccess.types?(list["view_documents"])
          rows["#{label}所需材料"] = Patient::LABELS.values_at(*list["required_documents"]).join("、").presence || "无需材料"
          rows["#{label}需授权"] = Patient::LABELS.values_at(*list["view_documents"]).join("、").presence || "无需授权"
        end
      end
      rows["邀请方式"] = Appointments::Dispatch::KINDS[data["kind"]]
      rows["原因"] = Appointments::Dispatch::RESULTS[data["reason"]]
      { "invited_at" => "发出时间", "deadline" => "接单截止" }.each do |key, label|
        rows[label] = Time.zone.iso8601(data[key]).strftime("%Y-%m-%d %H:%M:%S") if data[key].is_a?(String)
      rescue ArgumentError
        next
      end
      return Projection.new(rows.compact, false)
    end
    if log.category == "appointment" && Appointments::Scheduling::ACTIONS.key?(log.action)
      data = log.details
      rows = {}
      number = data["order_no"]
      rows["订单编号"] = number if number.is_a?(String) && BusinessNumber::FORMAT.match?(number)
      rows["变更前"] = Appointments::Settlement::HANDOFFS[data["before"]]
      rows["变更后"] = Appointments::Settlement::HANDOFFS[data["after"]]
      id = Directory.id(data["taker_id"])
      rows["指定人员"] = "##{id}" if id
      { "start_at" => "计划开始", "end_at" => "预计结束" }.each do |key, label|
        rows[label] = Time.zone.iso8601(data[key]).strftime("%Y-%m-%d %H:%M") if data[key].is_a?(String)
      rescue ArgumentError
        next
      end
      return Projection.new(rows.compact, false)
    end
    if log.category == "appointment" && Appointments::PaymentReceiver::ACTIONS.key?(log.action)
      data = log.details
      rows = { "支付状态" => Order::PAYMENTS[data["result"]], "核实原因" => Appointments::PaymentReceiver::ISSUES[data["issue"]],
        "下一步" => Appointments::Settlement::HANDOFFS[data["handoff"]] }
      rows["订单编号"] = data["order_no"] if data["order_no"].is_a?(String) && BusinessNumber::FORMAT.match?(data["order_no"])
      { "payable" => "应付金额", "paid" => "实付金额" }.each do |key, label|
        rows[label] = Yuan.format(data[key]) if data[key].is_a?(Integer) && data[key] >= 0
      end
      return Projection.new(rows.compact, false)
    end
    if log.category == "appointment" && Appointments::Coordination::ACTIONS.key?(log.action)
      data = log.details
      rows = {}
      number = data["order_no"]
      rows["订单编号"] = number if number.is_a?(String) && BusinessNumber::FORMAT.match?(number)
      rows["应付金额"] = Yuan.format(data["payable"]) if data["payable"].is_a?(Integer) && data["payable"] >= 0
      rows["变更前"] = Appointments::Coordination::STATES[data["before"]]
      rows["变更后"] = Appointments::Coordination::STATES[data["after"]]
      id = Directory.id(data["taker_id"])
      rows["方案人员"] = "##{id}" if id
      { "start_at" => "计划开始", "reply_due_at" => "答复截止" }.each do |key, label|
        rows[label] = Time.zone.iso8601(data[key]).strftime("%Y-%m-%d %H:%M") if data[key].is_a?(String)
      rescue ArgumentError
        next
      end
      return Projection.new(rows.compact, false)
    end
    if log.category == "patients" && Patients::Audit::ACTIONS.key?(log.action)
      return Projection.new(Patients::Audit.rows(log.details), false)
    end
    if Marketing::KINDS.key?(log.category) && log.details.is_a?(Hash)
      rows = { "reason" => "原因", "version" => "版本", "number" => "关联编号", "record_id" => "权益编号",
        "event_id" => "事件编号" }.filter_map do |key, label|
        value = log.details[key]
        [ label, value ] if value.is_a?(Integer) || value.is_a?(String)
      end.to_h
      if log.action == "plan.refund" && log.details["card_action"]
        facts = log.details
        rows["售后编号"] = facts["refund_no"]
        rows["处理范围"] = PassSales::Plan::ACTIONS[facts["card_action"]]
        rows["本次份额"] = "#{facts['units']} 次"
        rows["办理结果"] = PassSales::Plan::STATES[facts["step"]]
        rows["本笔金额"] = Yuan.format(facts["cents"]) if facts["cents"]
      end
      { "name" => "名称", "enabled" => "启用", "stock" => "总量", "per_user" => "每人上限", "category_id" => "分类",
        "terms" => "权益条件", "days" => "默认天数", "reissue_days" => "补发券有效期（天）",
        "activate_by" => "激活截止时间", "expires_at" => "到期时间" }.each do |key, label|
        next unless %w[before after].all? { |side| log.details[side].is_a?(Hash) }
        values = %w[before after].map { |side| log.details.dig(side, key) }
        rows[label] = values.map { |v| marketing_value(key, v) }.join(" → ") if values.first != values.last
      end
      return Projection.new(rows.merge(subsidy(log)), false)
    end
    if log.category == "personnel" && TakerChange::ACTIONS.key?(log.action)
      if log.action == "taker.schedule"
        day = log.details.fetch("day")
        before, after = log.details.values_at("before", "after")
        ids = [ before, after ].compact.flatten.flat_map { |slot| slot.fetch("service_ids", []) }
        names = Service.where(id: ids).pluck(:id, :name).to_h
        display = ->(slots) { !slots && day.size > 1 ? "沿用每周排班" : TakerSchedule.describe(slots, names) }
        changes = { "调整日期" => TakerSchedule.label(day), "变更前" => display.call(before), "变更后" => display.call(after) }
        affected = log.details["affected"]
        changes["受影响预约"] = "#{affected.size} 笔" if affected.is_a?(Array) && affected.any?
        return Projection.new(changes, false)
      end
      if TakerChange::PROJECT_ACTIONS.key?(log.action)
        states = log.action.in?(%w[taker.grant taker.revoke]) ? %w[未授权 已授权] : %w[未限制 已限制]
        rows = { "服务项目" => "#{log.details['service_name']} · ##{log.details['service_id']}", "操作原因" => log.details["reason"],
          "变更前" => log.details["before"] ? states.last : states.first, "变更后" => log.details["after"] ? states.last : states.first }
        return Projection.new(rows, false)
      end
      if TakerChange::DECISIONS.key?(log.action)
        rows = { "变更前" => Taker::STATUSES[log.details["before_status"]],
          "变更后" => Taker::STATUSES[log.details["after_status"]] }
        rows["操作原因"] = log.details["reason"] if log.details["reason"].is_a?(String)
        return Projection.new(rows.compact, false)
      end
      if log.action == "taker.bind"
        return Projection.new({ "账号绑定" => "已核实本人，首次绑定", "入驻状态" => "保持原状态" }, false)
      end
      if log.details["skill_id"]
        skill = Skill.find_by(id: log.details["skill_id"])
        rows = { "技能资质" => skill&.name || "—", "办理事项" => TakerChange::ACTIONS[log.action] }
        rows["办理结果"] = log.details["outcome"] if log.details["outcome"].in?(%w[免审通过 待审核 已通过 已驳回])
        return Projection.new(rows, false)
      end
      labels = TakerChange::FIELDS.slice(*Array(log.details["fields"])).values
      rows = { "变更字段" => labels.join("、") }
      { "area_id" => "主地区", "area_ids" => "服务范围" }.each do |key, label|
        values = %w[before after].map { |side| log.details.dig(side, key) }
        next if values.first == values.last

        areas = Area.where(id: values.flatten.compact).preload(parent: :parent).index_by(&:id)
        rows[label] = values.map do |ids|
          next "—" if ids.nil?
          next "主地区及全部下级" if ids == []

          Array(ids).map { |id| areas[id]&.full_path || "地区 ##{id}" }.join("、")
        end.join(" → ")
      end
      return Projection.new(rows, false)
    end
    if log.category == "catalog" && log.action == "skill.save"
      rows = { "原因" => log.details["reason"] }.compact
      { "name" => "名称", "kind" => "类型", "enabled" => "状态", "checks" => "认定要求", "sort" => "排序", "note" => "内部备注" }.each do |key, label|
        values = %w[before after].map { |side| log.details.dig(side, key) }
        next if values.first == values.last
        rows[label] = values.map { |v| { true => "启用", false => "停用", nil => "—" }.fetch(v, v) }.join(" → ")
      end
      return Projection.new(rows.merge(subsidy(log)), false)
    end
    if log.category == "catalog" && log.action == "service.save"
      cover = { "add" => "上传", "replace" => "更换", "remove" => "移除" }[log.details["cover_change"]]
      rows = { "原因" => log.details["reason"], "版本" => log.details["version"], "项目封面" => cover }.compact
      { "name" => "名称", "category_id" => "分类", "code" => "服务编号", "duration" => "分钟", "enabled" => "履约",
        "location_type" => "地点", "sort" => "排序", "price" => "售价（分）", "original_price" => "划线价（分）",
        "deleted_at" => "归档时间", "recommend" => "推荐", "details" => "介绍与须知", "rules" => "预约和权益条件", "requirements" => "技能和资质", "note" => "内部备注" }.each do |key, label|
        values = %w[before after].map { |side| log.details.dig(side, key) }
        if key == "rules"
          previous, current = Array(log.details["earnings"]).map { |rule| ServiceCommission.describe(rule) }
          if previous && current
            [ "基础佣金", "加时佣金" ].each_with_index do |name, index|
              rows[name] = [ previous[index], current[index] ].join(" → ") if previous[index] != current[index]
            end
          end
          values = values.map { |v| v.is_a?(Hash) ? v.except("commission") : v }
        end
        rows[label] = values.map { |v| v.nil? ? "—" : v.to_s }.join(" → ") if values.first != values.last
      end
      return Projection.new(rows.merge(subsidy(log)), false)
    end
    if log.category == "catalog" && log.action == "category.save"
      rows = { "原因" => log.details["reason"], "版本" => log.details["version"] }.compact
      rows["状态"] = log.details["transition"] if log.details["transition"].present?
      { "name" => "名称", "state" => "状态", "parent_id" => "上级编号", "position" => "展示位置",
        "sort_order" => "排序", "description" => "简介", "note" => "内部备注" }.each do |key, label|
        next if rows.key?(label)
        values = %w[before after].map { |side| log.details.dig(side, key) }
        next if values.first == values.last

        rows[label] = values.map { |v| (key == "state" ? Category::STATES[v] : v).presence || "—" }.join(" → ")
      end
      return Projection.new(rows.merge(subsidy(log)), false)
    end
    if log.category == "membership" && log.details.is_a?(Hash)
      rows = { "version" => "规则版本", "reason" => "原因", "number" => "关联编号",
        "previous" => "原等级", "current" => "现等级" }.filter_map do |key, title|
        value = log.details[key]
        [ title, value ] if value.is_a?(Integer) || value.is_a?(String)
      end
      if log.action == "membership.fee"
        fields = log.details
        rows << [ "售后编号", fields["refund_no"] ]
        rows << [ "办理方式", { "approve" => "核准", "reject" => "驳回", "retry" => "补办资格", "requested" => "重提申请" }[fields["operation"]] ]
        rows << [ "本笔金额", Yuan.format(fields["cents"]) ] if fields["cents"]
      end
      rows << [ "生效时间", log.created_at.strftime("%Y-%m-%d %H:%M:%S") ] if log.action == "membership.configure"
      decision = { "approve" => "审核通过", "reject" => "已驳回", "manual" => "指定等级", "recommended" => "采纳建议",
        "keep" => "保留当前等级" }[log.details["decision"]]
      rows << [ "审核决定", decision ] if decision
      return Projection.new(rows.to_h.merge(subsidy(log)), false)
    end
    if log.category == "points" && log.details.is_a?(Hash)
      labels = log.action == "points.adjust" ?
        { "operation_id" => "操作编号", "delta" => "变动数量", "balance" => "调整后余额", "correction_id" => "纠正原操作" } :
        { "days_before" => "原有效天数", "days_after" => "新有效天数", "version" => "配置版本" }
      rows = labels.filter_map do |key, label|
        value = log.details[key]
        [ label, value.zero? && key.start_with?("days_") ? "永久" : value ] if value.is_a?(Integer)
      end
      rows << [ "补贴原因", log.details["reason"] ] if log.details["subsidy"] && log.details["reason"].present?
      if log.action == "points.configure" && log.details["after"].is_a?(Hash)
        { "redeem" => "服务抵扣", "cap" => "上限（%）", "per_yuan" => "每元所需积分", "reward" => "实付每元赠分",
          "expired_point_days" => "过期积分补用期（天）" }.each do |key, label|
          values = %w[before after].map { |side| log.details.dig(side, key) }
          rows << [ label, values.map { |v| key == "redeem" ? (v ? "开启" : "关闭") : v }.join(" → ") ] if values.first != values.last
        end
      end
      return Projection.new(rows.to_h.merge(subsidy(log)), false)
    end
    return directory_summary(log.details, log.action) if log.directory_change?

    details = log.details
    return Projection.new({}, !details.nil?) unless details.is_a?(Hash)

    allowed = RULES.fetch(log.action, {}).each_with_object({}) do |(key, rule), fields|
      next unless details.key?(key)

      value = safe_value(key, details[key], rule)
      fields[key] = value unless value.nil?
    end
    rows = allowed.to_h { |key, value| [ LABELS.fetch(key), display_value(value) ] }
    Projection.new(rows, allowed != details)
  end

  def self.marketing_value(key, value)
    return "不限" if %w[stock per_user].include?(key) && value.nil?
    if %w[expires_at activate_by].include?(key) && value.is_a?(String)
      return Time.iso8601(value).in_time_zone.strftime("%Y-%m-%d %H:%M")
    end
    return "—" if value.nil?
    return value ? "启用" : "停用" if [ true, false ].include?(value)
    return value.to_s if value.is_a?(Integer) || value.is_a?(String)
    return "—" unless key == "terms" && value.is_a?(Hash)

    fields = { "scope" => "范围", "category_id" => "分类", "items" => "项目", "plans" => "套餐", "discount" => "减额（分）",
      "minimum" => "门槛（分）", "points" => "叠加积分", "days" => "有效天数", "start" => "开始", "end" => "截止（不含）",
      "price" => "售价（分）", "activation" => "生效", "activate_days" => "激活期限（天）", "gift" => "转赠" }
    labels = { "all" => "全部项目", "plans" => "指定套餐", "items" => "指定项目", "category" => "分类含下级",
      "purchase" => "购买", "first" => "首次核销", true => "允许", false => "禁止" }
    parts = fields.filter_map do |field, name|
      v = value[field]
      v = v.join("、") if v.is_a?(Array) && v.all? { |id| id.is_a?(String) || id.is_a?(Integer) }
      "#{name} #{labels.fetch(v, v)}" if v.is_a?(Integer) || v.is_a?(String) || labels.key?(v)
    end
    if value["groups"].is_a?(Hash)
      value["groups"].each do |name, group|
        next unless group.is_a?(Hash) && group["units"].is_a?(Integer) && group["items"].is_a?(Array) && group["items"].all?(String)
        parts << "#{group['title'] || name} #{group['units']} 次（#{group['items'].join('、')}）"
      end
    end
    parts.join(" · ")
  rescue ArgumentError
    "—"
  end

  def self.safe_value(key, value, rule)
    if key.in?(%w[fields filter_types])
      return unless value.is_a?(Array)

      names = value & rule
      return names if value.empty? || names.any?
      return
    end
    case rule
    when Array then value if rule.include?(value)
    when Range then value if value.is_a?(Integer) && rule.cover?(value)
    when Regexp then value if value.is_a?(String) && rule.match?(value)
    when :ids then value if value.is_a?(Array) && value.all? { |id| id.is_a?(Integer) && id.positive? }
    when :boolean then value if value == true || value == false
    when :count then value.size if value.is_a?(Array)
    when :app_reason then AppConfiguration.audit_reason(value)
    end
  end

  def self.display_value(value)
    case value
    when Array then value.presence&.join("、") || "无"
    when TrueClass then "是"
    when FalseClass then "否"
    else value
    end
  end

  # Only field labels and the version are projected. Retained snapshots,
  # internal notes and reasons are not echoed into the operation log.
  def self.directory_summary(details, action)
    return Projection.new({}, false) unless details.is_a?(Hash)

    rows = {}
    version = details["version"]
    rows["配置版本"] = version if version.is_a?(Integer) && ID.cover?(version)
    before, after = details.values_at("before", "after")
    if before.is_a?(Hash) && after.is_a?(Hash)
      kind = action.delete_prefix("directory.")
      if kind == "booking_leads"
        reminder = Appointments::BookingReminder
        return Projection.new(rows, true) unless reminder.valid_leads?(after[kind])
        old = before[kind] || reminder::DEFAULTS
        rows["变更字段"] = Directory::Change::LABELS.fetch(kind)
        rows["变更前"] = before["unpublished"] || !reminder.valid_leads?(old) ? "原设置待核实" : "提前 #{old.join("、")} 分钟"
        rows["变更后"] = "提前 #{after[kind].join("、")} 分钟"
        return Projection.new(rows, false)
      end
      if Directory::BuyerNoticeRules::FIELDS.key?(kind)
        return Projection.new(rows, true) unless before.key?(kind) && Directory::BuyerNoticeRules.valid?(kind, after[kind])

        original = Directory::BuyerNoticeRules.describe(kind, before[kind])
        return Projection.new(rows, true) unless original

        rows["变更字段"] = Directory::BuyerNoticeRules::LABELS.fetch(kind)
        rows["变更前"] = before["unpublished"] == true ? "未发布（#{original}）" : original
        rows["变更后"] = Directory::BuyerNoticeRules.describe(kind, after[kind])
        return Projection.new(rows, false)
      end
      if Directory::Change::NOTICE_EVENTS.key?(kind)
        labels = { true => "开启", false => "关闭" }
        return Projection.new(rows, true) unless [ before, after ].all? { |values| labels.key?(values[kind]) }
        rows["变更字段"] = Directory::Change::NOTICE_LABELS.fetch(kind)
        rows["变更前"] = labels.fetch(before[kind])
        rows["变更后"] = labels.fetch(after[kind])
        return Projection.new(rows, false)
      end
      if [ before, after ].all? { |values| values["patient_limit"].is_a?(Integer) && values["patient_limit"].between?(1, 2**31 - 1) }
        rows["变更前"] = "#{before["patient_limit"]} 份"
        rows["变更后"] = "#{after["patient_limit"]} 份"
      end
      if after.key?("verification_required")
        labels = { true => "开启", false => "关闭", nil => "未设置" }
        rows["变更前"] = labels[before["verification_required"]]
        rows["变更后"] = labels[after["verification_required"]]
        rows["变更字段"] = Directory::Change::LABELS["verify_mobile"]
      end
      %w[material_minutes material_lead].each do |key|
        next unless after.key?(key)
        rows["变更前"] = before[key].is_a?(Integer) ? "#{before[key]} 分钟" : "未设置"
        rows["变更后"] = after[key].is_a?(Integer) ? "#{after[key]} 分钟" : "未设置"
      end
      if after["reply_minutes"].is_a?(Integer)
        rows["变更前"] = before["reply_minutes"].is_a?(Integer) ? "#{before["reply_minutes"]} 分钟" : "未设置"
        rows["变更后"] = "#{after["reply_minutes"]} 分钟"
      end
      if after["complete_hours"].is_a?(Integer)
        rows["变更前"] = "#{before["complete_hours"]} 小时"
        rows["变更后"] = "#{after["complete_hours"]} 小时"
      end
      (Directory::TRAVEL.keys + %w[payment_minutes accept_minutes wait_minutes]).each do |key|
        if before[key].is_a?(Integer) && after[key].is_a?(Integer) && before[key] != after[key]
          rows["变更前"] = "#{before[key]} 分钟"
          rows["变更后"] = "#{after[key]} 分钟"
        end
      end
      labels = Directory::Change::LABELS.filter_map { |key, label| label if before[key] != after[key] }
      rows["变更字段"] = labels.join("、") if labels.any?
    end
    Projection.new(rows, false)
  end

  private_class_method :safe_value, :display_value, :directory_summary
end
