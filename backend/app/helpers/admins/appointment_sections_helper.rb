module Admins::AppointmentSectionsHelper
  # Presentation only: use the same objects/conditions already supplied to the
  # original order detail. Never query additional records for a summary.
  def appointment_pending_tasks(order, cases)
    return [] unless user_access.coordinate_orders?

    tasks = []
    add = ->(title, label, description, anchor, urgent = false) do
      tasks << { title: title, label: label, description: description, anchor: anchor, urgent: urgent }
    end
    cases.select(&:open?).each do |task|
      data = task.item
      late = task.overdue?(:response) || task.overdue?(:feedback)
      add.call("订单投诉", late ? "投诉超时" : Appointments::ComplaintCase::STATES.fetch(data["status"]),
        data["type"], "complaint-#{data['no']}", late)
    end
    order.service_refunds.each do |item|
      label = if item["status"] == "requested"
        "待审核"
      elsif item["issue"]
        "待核账"
      elsif service_follow_up(order, item)
        "待复核"
      elsif item["status"] == "approved"
        "核准待出款"
      end
      if label
        add.call("服务退款", label, "申请金额 #{financial_amount(item['requested_cents'], fallback: '未填写')}",
          "service-refund-#{item['refund_no']}", item["issue"].present?)
      end
    end
    if order.cancellation.present? && (order.cash_refund_pending? || order.cancellation_request&.dig("status").in?(%w[requested approved failed]) ||
        order.cancellation_request&.dig("issue") || order.cancellation_request&.dig("follow_up").present? || order.cancellation["party"] == "unknown")
      add.call("取消与退款", "待核对", order_list_progress(order), "cancellation")
    end
    if order.compensation&.dig("status") == "pending"
      add.call("出发与到场补偿", "待审核", "核对本单申请", "compensation")
    end
    order.pass_returns.select { |item| item["status"] == "requested" }.each do |item|
      add.call("原卡退次", "待审核", item["name"], "return-#{item['number']}")
    end
    order.benefit_reviews.select { |item| item["status"].in?(%w[requested pending]) }.each do |item|
      add.call("退分退券", Appointments::BenefitRequest::STATES.fetch(item["status"]), "核对本单权益", "benefit-#{item['number']}")
    end
    if Appointments::Coordination.open?(order) && @history
      late = @due && @due <= Time.current
      add.call("客服协调", coordination_status(order), "核对本单安排", "coordination", late)
    end
    add.call("预约时间", "待补时间", "核对可约时段", "schedule") if @time_needed
    if @dispatch_events && (@can_dispatch || arrangement_state(order) == "expired")
      late = arrangement_state(order) == "expired"
      add.call("派单与邀请", late ? "接单已超时" : "待平台派单", "核对当前人员安排", "dispatch", late)
    end
    if Appointments::Materials.open?(order) && Appointments::Materials.needed?(order)
      state = Appointments::Materials.state(order)
      if state.in?(%w[unconfirmed missing consent])
        late = Appointments::Materials.overdue?(order)
        add.call("本单材料", late ? "补交超时" : Appointments::Materials::LABELS.fetch(state),
          Appointments::Materials::LABELS.fetch(state), "materials", late)
      end
    end
    if order.assignment["status"] == "accepted" || order.details["unfulfilled"] || order.details["fulfillment_events"]
      visit = order.fulfillment
      if visit["state"] == "pending" || visit.dig("absence", "state") == "reported" || visit["blocked"] || visit["pass_review"]
        add.call("到场核实", "待核实", "查看本单履约记录", "fulfillment", true)
      end
    end
    if @change_visible && (@exit_pending || @open_change || @review)
      add.call("换人和改期", "待跟进", @exit_pending ? "退出待审核" : Appointments::Change::STATES[@plan["state"]].presence || "核对原安排", "change")
    end
    if order.fulfillment["started_at"] && order.fulfillment["termination"] && !order.fulfillment.dig("termination", "result")
      add.call("服务中断", "待核实", "查看本单完单记录", "completion", true)
    end
    if @ledger.rows.any? || order.details["overtime_events"]
      progress = extra_progress(order, @ledger.rows)
      if progress && progress.match?(/待核|待审|待出款|退款失败|待退费|待复核/)
        add.call("加时补款", progress, "核对本单加时记录", "overtime", progress.include?("待核账"))
      end
    end
    Array(@reviews).each do |review|
      if review.follow_up&.dig("status").in?(%w[pending processing])
        add.call("差评跟进", "待跟进", "评价 ##{review.id}", "low-#{review.id}")
      end
      if (appeal = review.appeal) && appeal["status"].in?(%w[pending processing])
        add.call("评价申诉", "待办理", "评价 ##{review.id}", "appeal-#{appeal['no']}")
      end
    end
    Array(@buyer_notice_tasks).each do |notice|
      add.call("下单人公众号提醒", Admins::BuyerNoticeTasks::STATES.fetch(notice.task_progress),
        Appointments::BuyerNotice::LABELS.fetch(notice.task_status), notice.task_section)
    end
    tasks.each_with_index.sort_by { |task, index| [ task[:urgent] ? 0 : 1, index ] }.map(&:first)
  end

  # A server-side form error without a fragment should still open its
  # original area. Hash targets take precedence when they exist on the page.
  def appointment_section_hint(order)
    if @case_input
      "order-reviews"
    elsif @complaint_input || @compensation_input || @pass_number || @benefit_number || @review_number || @refund_edits
      "order-aftercare"
    elsif @extra_number
      "order-overtime"
    elsif (@recovery_id || @commission_id) && (@recovery_id || @commission_id) != order.id
      "order-overtime"
    elsif @recovery_id || @commission_id || @plan_error || @time_error || @change_error || @dispatch_error ||
          params[:candidates].present? || params[:plan_date].present? || params[:slot_date].present? || params[:change_date].present?
      "order-fulfillment"
    else
      "order-info"
    end
  end
end
