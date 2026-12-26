module Admins
  # This projection has no delivery or completion action. Only the original
  # order and the original notification can resolve the item.
  class BuyerNoticeTasks
    REFUNDS = { "appointment.refund_requested" => "退款申请受理提醒", "appointment.refund_succeeded" => "退款成功提醒",
      "appointment.refund_failed" => "退款终止提醒" }.freeze
    ISSUES = { "appointment.accepted" => "接单提醒", "appointment.material_needed" => "补交提醒",
      "appointment.material_reminder" => "截止提醒", "appointment.submitted" => "完单提醒",
      "appointment.change_proposed" => "变更答复提醒", "appointment.change_applied" => "变更生效提醒",
      "appointment.exit_approved" => "退出通过提醒", "appointment.exit_rejected" => "退出驳回提醒",
      "appointment.paid" => "支付成功提醒", "appointment.started" => "开始服务提醒", "appointment.completed" => "正式完成提醒",
      "appointment.proposed" => "协调方案提醒", "appointment.booking_reminder" => "预约开始前提醒" }.merge(REFUNDS).freeze
    STATES = { "notice_exhausted" => "发送失败", "notice_unknown" => "发送结果待核实" }.freeze

    def initialize(access)
      raise Patients::Denied unless access.coordinate_orders?
      @scope = access.orders.appointments.where(status: %w[coordinating pending_confirmation scheduled in_service pending_completion completed cancelled])
    end

    def rows(order_id: nil, filters: {})
      orders = order_id ? @scope.where(id: order_id) : @scope.where(filters.slice(:app_id))
      orders = orders.where("orders.order_no LIKE ?", "%#{Order.sanitize_sql_like(filters[:q])}%") if filters[:q].present?
      candidates = Notification.where(subject_type: "Order", subject_id: orders.select(:id), event: ISSUES.keys)
        .where("payload #> '{target,order_notice,importance,important}' = 'true'::jsonb")
        .where("response_data ->> 'finished_at' IS NOT NULL").where(<<~SQL.squish)
          (notifications.status = 'failed' AND response_data #>> '{messages,0,buyer_state}' = 'exhausted') OR
          (notifications.status = 'sending' AND response_data #>> '{messages,0,stage}' = 'awaiting_verification')
        SQL
      candidates = candidates.where(event: filters[:issue]) if filters[:issue]
      checked = candidates.find_each.filter_map { |row| [ row.id, row.attempt_count ] if actionable?(row) }

      # Keep the final scope and result checks in the paged query too. A
      # concurrent manual attempt must not inherit the old attempt's check.
      targets = checked.empty? ? candidates.none : candidates.where([ :id, :attempt_count ] => checked)
      orders.joins("JOIN notifications n ON n.subject_id = orders.id").where("n.id IN (?)", targets.select(:id))
        .where("orders.status <> 'cancelled' OR n.event IN (?)", REFUNDS.keys)
        .select(<<~SQL.squish).readonly
          orders.id, orders.app_id, orders.order_no, 'notice' AS task_kind, NULL::text AS task_no,
          n.event AS task_status, n.response_data #>> '{messages,0,last_attempt_at}' AS opened_at,
          NULL::text AS respond_by, NULL::text AS resolve_by, FALSE AS response_late, FALSE AS feedback_late,
          'buyer-notice-' || (n.payload #>> '{target,order_notice,event_id}') AS task_section,
          NULL::text AS deadline, NULL::bigint AS leave_person, NULL::bigint AS target_id, NULL::text AS related_no,
          1::bigint AS related_count, CASE WHEN n.status = 'sending' THEN 'notice_unknown' ELSE 'notice_exhausted' END AS task_progress
        SQL
    end

    private

    def actionable?(row)
      return unless row.results.one? && row.scheduled_at.nil?
      item = row.results.first
      return unless item.is_a?(Hash) && item["message_id"] == "template"
      finished = Time.iso8601(row.response_data.fetch("finished_at"))
      return unless Time.iso8601(item.fetch("last_attempt_at")) <= finished
      if row.status == "sending"
        return unless item.values_at("status", "stage", "provider_state") == %w[sending awaiting_verification unknown]
      else
        return unless Appointments::BuyerNoticeRetry.for(row)&.exhausted?(item)
      end

      Appointments::BuyerNotice.check!(row, follow_up: true)
      proof = row.payload.dig("target", "order_notice")
      return unless proof["event_id"].is_a?(Integer) && proof["importance"]["publication"].is_a?(Integer)
      record = @record ||= Setting.find_by!(key: "notifications")
      return unless published?(record, Directory::BuyerNoticeRules::EVENTS.key(row.event), true, proof["importance"], row)
      return true if row.status == "sending"

      published?(record, Directory::BuyerNoticeRules::RETRY, proof["retry"]["minutes"], proof["retry"], row)
    rescue Notifications::Error, ActiveRecord::RecordNotFound, ArgumentError, KeyError, TypeError
      false
    end

    def published?(record, kind, value, source, row)
      id = source["publication"]
      return unless id.is_a?(Integer)
      @publications ||= {}
      log = @publications[[ kind, id ]] ||= Directory::Change.history(kind, record).find_by(id: id)
      log && log.created_at <= row.created_at && Directory::BuyerNoticeRules.published?(kind, value, log)
    end
  end
end
