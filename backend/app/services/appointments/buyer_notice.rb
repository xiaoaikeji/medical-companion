module Appointments
  # Only a verified order event may create a template for the original buyer.
  # A worker or support recipient of the same event is a different route.
  class BuyerNotice
    class Skip < Notifications::Error; end
    class PreflightUnavailable < Notifications::Error; end

    EVENTS = {
      "appointment.accepted" => [ "已接单", "服务人员已接单，请回到订单查看安排" ],
      "appointment.material_needed" => [ "待补充", "请回到订单补充资料或确认授权" ],
      "appointment.material_reminder" => [ "待补充", "请及时回到订单补充资料或确认授权" ],
      "appointment.submitted" => [ "待确认", "服务已结束，请回到订单确认完成" ],
      "appointment.change_proposed" => [ "待答复", "有新的预约方案，请回到原单核对并答复" ],
      "appointment.change_applied" => [ "已变更", "预约安排已变更，请回到原单查看" ],
      "appointment.exit_approved" => [ "安排变更", "预约安排有更新，请回到原单查看" ],
      "appointment.exit_rejected" => [ "安排更新", "预约安排有更新，请回到原单查看" ],
      "appointment.paid" => [ "已支付", "预约支付成功，请回到订单查看进度" ],
      "appointment.started" => [ "服务中", "服务已开始，请回到订单查看进度" ],
      "appointment.completed" => [ "已完成", "服务已完成，请回到订单查看结果" ],
      "appointment.proposed" => [ "待答复", "有新的协调方案，请回到原单查看并答复" ],
      "appointment.booking_reminder" => [ "待服务", "预约时间将近，请回到原单核对服务安排" ],
      "appointment.refund_requested" => [ "申请已受理", "本笔退款申请已受理，请回原单查看进度" ],
      "appointment.refund_succeeded" => [ "退款成功", "本笔退款成功，请回原单查看明细" ],
      "appointment.refund_failed" => [ "终止未退款", "本笔退款已核实终止，未退款，请回原单查看" ]
    }.freeze

    LABELS = {
      "appointment.accepted" => "服务人员已接单", "appointment.material_needed" => "待补充材料或授权",
      "appointment.material_reminder" => "补交截止前提醒", "appointment.submitted" => "待确认服务完成",
      "appointment.change_proposed" => "预约变更待答复", "appointment.change_applied" => "预约变更已生效",
      "appointment.exit_approved" => "服务人员退出已通过", "appointment.exit_rejected" => "服务人员退出未通过",
      "appointment.paid" => "预约支付成功", "appointment.started" => "服务已开始", "appointment.completed" => "服务正式完成",
      "appointment.proposed" => "协调方案待答复", "appointment.booking_reminder" => "预约开始前提醒",
      "appointment.refund_requested" => "退款申请已受理", "appointment.refund_succeeded" => "本笔退款成功",
      "appointment.refund_failed" => "本笔退款已终止"
    }.freeze

    def self.fields(event)
      status, tip = EVENTS.fetch(event)
      { status: { label: "办理状态", example: status }, tip: { label: "进度提示", example: tip },
        occurred_at: { label: "进度更新时间", type: "time", example: "2026-12-26 09:15" } }
    end

    def self.valid_mapping?(mapping)
      mapping.is_a?(Hash) && mapping.values.intersect?(%w[status tip]) && mapping.all? do |key, value|
        case key.sub(/\d+\z/, "")
        when "time", "date" then value == "occurred_at"
        when "phrase" then value == "status"
        when "thing", "first", "keyword", "remark" then value.in?(%w[status tip])
        else false
        end
      end
    end

    def initialize(order, event, lock_segment: false)
      @order, @event = order, event
      if BuyerRefundEvidence::ACTIONS.key?(event.action) || BuyerRefundEvidence::EVENTS.value?(event.action)
        @refund = BuyerRefundEvidence.recheck(order, event, lock_segment: lock_segment)
        raise Skip, "本笔退款提醒依据已变化" unless @refund
      end
      @key = @refund&.event || BuyerProgress.key_for(event.action)
      @progress = BuyerProgress.new(order, event) if BuyerProgress::ACTIONS.key?(event.action)
    end

    # The caller holds the original order lock. Deduplicate independently of
    # the selected sender, including rejected/uncertain attempts.
    def queue
      existing = original
      return existing if existing
      return :pending if Log.exists?(category: "notification", action: "notification.order_skipped", correlation_id: node)

      verify!
      Notifications::TemplateMessages.new(@account).deliver(event: @key, subject: @order, recipients: [ @recipient ],
        data: values, idempotency_key: node, order_notice: proof(Directory::BuyerNoticeRules.retry_schedule,
          Directory::BuyerNoticeRules.importance(@key))).sole
    rescue Notifications::Error, ActiveRecord::RecordNotFound, KeyError, ArgumentError, TypeError => error
      reason = error.is_a?(Skip) ? error.message : "订单提醒配置或收件人待核实"
      skip(reason)
      :pending
    end

    def skip(reason = "原订单提醒节点已失效")
      return if original || Log.exists?(category: "notification", action: "notification.order_skipped", correlation_id: node)
      Log.record!(source: "job", category: "notification", action: "notification.order_skipped", target: @order,
        correlation_id: node, details: { event_id: @event.id, reason: reason })
      nil
    end

    def self.check!(row, token: nil, follow_up: false)
      Order.uncached do
        target = row.payload.fetch("target")
        order = Order.appointments.find(row.subject_id) if row.subject_type == "Order"
        raise Skip, "原预约或通知凭证不符" unless order && target["order_notice"].is_a?(Hash) && !target["callback_id"]
        event = Log.find_by!(id: target["order_notice"]["event_id"], category: "appointment", target_type: "Order", target_id: order.id)
        new(order, event).check!(row, target, token, follow_up)
      end
    rescue ActiveRecord::RecordNotFound, KeyError, ArgumentError, TypeError, ActiveRecord::Encryption::Errors::Base
      raise Skip, "原预约或通知凭证不符"
    end

    def check!(row, target, token, follow_up)
      raise Skip, "原预约或通知凭证不符" unless @key == row.event
      verify!
      snapshot = target.fetch("order_notice")
      unless original&.id == row.id && snapshot == proof(snapshot["retry"], snapshot["importance"]) && target["channel_type"] == "wechat_official_account" &&
          target["app_id"] == @account.id && target["appid"] == @account.appid && target["user_app_id"] == @recipient.id &&
          row.messages == [ Notifications::TemplateMessages.message(@binding, values) ]
        raise Skip, "原安排、收件人或通知配置已变化"
      end
      result = row.result_for("template")
      if @key == BookingReminder::EVENT && !follow_up && !BookingReminder.sendable?(@event.details)
        reason = "已到下一次提醒时间，不再发送较早的提醒"
        if row.status == "sending" && result["attempt_kind"] == "manual" && result["history"].present?
          raise BuyerNoticeRetry::ResendDenied, reason
        end
        raise Skip, reason
      end
      if result["attempt_kind"] == "automatic" && result["stage"] == "request_started"
        BuyerNoticeRetry.for(row)&.check!
      end
      check_channel!(token) if token
    end

    private

    def original
      Notification.where(subject: @order, event: @key)
        .where("payload #>> '{target,order_notice,node}' = ?", node).order(:id).first
    end

    def verify!
      unless EVENTS.key?(@key) && @event.category == "appointment" && @event.target_type == "Order" &&
          @event.target_id == @order.id && (@refund || InvitationNotice.current_buyer_event?(@order, @event))
        raise Skip, "提醒事项已变化"
      end
      settings = Setting.find_by(key: "notifications")
      @config = settings&.settings&.dig("events", @key)
      raise Skip, "订单提醒未启用" unless @config.is_a?(Hash) && @config["enabled"] == true
      # Both records use the same log sequence, even if two edits land in
      # the same microsecond. A later re-enable only applies to new events.
      kind = Directory::Change::NOTICE_EVENTS.key(@key)
      @switch_log = Directory::Change.history(kind, settings).maximum(:id)
      raise Skip, "提醒开关已变更，旧事项不补发" if @switch_log && @switch_log > @event.id
      # The confirming log freezes lead times. Later edits do not cancel an
      # already queued node or replace its receipt.
      @config = @config.except("lead_minutes") if @key == BookingReminder::EVENT
      @source = @order.app
      raise Skip, "原预约来源不符" unless @order.details["source"]&.slice("platform", "appid") == Order.origin_for(@source).slice("platform", "appid")
      @route = NoticeAccount.new(@source)
      @account = @route.account
      raise Skip, "原小程序未指定可用的订单通知公众号" unless @account && @route.version.present? && !@route.changed_after?(@event)
      @binding = Notifications::AccountConfiguration.new(@account).data.dig("template_bindings", @key)
      unless @binding.is_a?(Hash) && %w[template_id title revision bound_at content_digest].all? { |key| @binding[key].is_a?(String) && @binding[key].present? } &&
          @binding["fields"].is_a?(Hash) && self.class.valid_mapping?(@binding["mapping"]) &&
          @binding["mapping"].keys.sort == @binding["fields"].keys.sort &&
          Time.zone.iso8601(@binding.fetch("bound_at")) <= @event.created_at
        raise Skip, "未绑定有效的订单提醒模板"
      end
      verify_identity!
    end

    def verify_identity!
      raise Skip, "下单账号不可用" unless User.exists?(id: @order.user_id, platform: "wechat", status: "active")
      identities = UserApp.where(provider: "wechat", appid: @route.peers, user_id: @order.user_id)
      @buyer = identities.where(appid: @source.appid).sole
      @recipient = identities.where(appid: @account.appid).sole
      unionid = @buyer.unionid
      unless @buyer.openid.present? && @recipient.openid.present? &&
          @buyer.status == "active" && @recipient.status == "active" && @buyer.created_at <= @order.created_at &&
          @recipient.created_at <= @event.created_at && unionid.present? && unionid == @recipient.unionid &&
          identities.where.not(unionid: [ nil, "" ]).distinct.pluck(:unionid) == [ unionid ] &&
          Wechat::UserIdentity.find_shared_users(@source, @route.peers, unionid).map(&:id) == [ @order.user_id ]
        raise Skip, "下单账号与公众号身份无法核对"
      end
      @fan = @recipient.official_account_fan
      raise Skip, "下单人未关注或已取关" unless @fan&.subscribed? &&
        (!@fan.subscribed_at || @fan.subscribed_at <= @event.created_at)
    rescue ActiveRecord::RecordNotFound, ActiveRecord::SoleRecordExceeded
      raise Skip, "下单账号的微信身份缺失或有冲突"
    end

    def node
      return @refund.node if @refund
      @node ||= begin
        reference = @event.details.values_at("request_id", "attempt_no", "version") unless @progress
        Digest::SHA256.hexdigest([ @order.id, @order.user_id, @key, reference ].to_json)
      end
    end

    def values
      status, tip = EVENTS.fetch(@key)
      if @event.action == "appointment.partial"
        status, tip = "已处理", "提前结束，已处理，请回到订单查看结果"
      end
      { "status" => status, "tip" => tip, "occurred_at" => @refund&.occurred_at || @progress&.occurred_at || @event.created_at }
    end

    def proof(schedule, importance)
      # Issuing an invitation changes the attempt, not the payment receipt.
      attempt = @order.assignment["attempt_no"] unless @key == "appointment.paid"
      stamp = [ @route.version, @binding, @config, @route.peers.sort, @source.open_platform_account_id,
        @source.lock_version, @account.lock_version, @source.app_authorization&.event_at, @account.app_authorization&.event_at,
        @switch_log, @buyer.id, @buyer.openid, @recipient.id, @recipient.openid, @recipient.unionid,
        @fan.subscribed_at, @fan.unsubscribed_at, @fan.event_at ]
      if @refund
        # Only this refund's evidence, never the running total, later attempts
        # or the state of separate benefit and commission tasks.
        stamp << [ node, @refund.kind, @refund.occurred_at.iso8601(6), @refund.amount_cents, @refund.payer_refund_cents ]
      else
        stamp.concat([ @order.details["arrangement_revision"], attempt, @order.scheduled_at ])
      end
      stamp << [ @event.action, @progress.occurred_at.iso8601(6) ] if @progress
      stamp << schedule.sort if schedule.is_a?(Hash)
      stamp << [ "importance", importance.sort ] if importance.is_a?(Hash)
      { "event_id" => @event.id, "node" => node, "version" => AppConfiguration.new(@source).digest(stamp),
        "retry" => schedule, "importance" => importance }.compact
    end

    # A failed preflight has not attempted a send. Only the actual send can
    # produce an unknown receipt. Never hold the order lock across either call.
    def check_channel!(token)
      matches = Wechat::OfficialAccountMessageClient.new.templates(token).select { |item| item["template_id"] == @binding["template_id"] }
      template = matches.first if matches.one?
      unless template && template["title"] == @binding["title"] && Digest::SHA256.hexdigest(template["content"]) == @binding["content_digest"] &&
          Notifications::TemplateMessages.fields(template["content"]) == @binding["fields"]
        raise Skip, "公众号模板已失效或已变更"
      end
      profile = Wechat::OfficialAccountFanClient.new.profile(token, @recipient.openid)
      raise Skip, "公众号关注身份已变化" unless profile["subscribe"] == 1 && profile["unionid"] == @buyer.unionid
    rescue Wechat::BaseClient::Rejected
      raise Skip, "公众号模板或关注身份无权核实"
    rescue HttpConnection::Unavailable
      raise PreflightUnavailable, "暂时无法核对公众号模板或关注身份，尚未发送"
    end
  end
end
