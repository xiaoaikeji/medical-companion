module Admins::DashboardHelper
  def receipt_warning(record)
    payment = record.payment
    pending = Admins::ReceiptTasks::STATES.fetch("query")
    return pending if payment["issue"] == "unknown"

    issue = Appointments::PaymentReceiver::ISSUES[payment["issue"]]
    return issue if issue.present?
    return "原资格已变化，请核对本笔会费和售后进度" if record.state == "reconcile"
    return unless record.state.in?(%w[paying reserved]) && payment["prepay_attempted"] && payment["prepay_outcome"] != "rejected"
    return "关单待核实" if payment["closing"]
    return pending if payment["prepay_outcome"] == "unknown"

    deadline = record.is_a?(PassPurchase) ? record.snapshot["payment_deadline"] : record.expires_at
    "付款期限已过，请核实原交易" if deadline && deadline.to_time <= Time.current
  end

  def task_number(row)
    return "评价 ##{row.task_no}" if row.task_kind == "low"
    return "关联 #{row.related_count} 笔" if row.related_count > 1

    return if row.task_status == "purchase" && row.task_no.to_s.start_with?("benefit.")

    row.task_no
  end

  def task_detail_link(row, context)
    label = "查看原单"
    url = if row.leave_person
      label = "查看申请"
      admins_leave_path("#{row.leave_person}-#{row.task_no}", context.merge(anchor: "leave-order-#{row.id}"))
    elsif row.task_status == "purchase"
      admins_benefit_path("plan", row.id, context)
    elsif row.task_status.in?(%w[fee level])
      label = "查看会员" if row.task_status == "level"
      context[:fee_id] = row.id if row.task_status == "fee"
      admins_user_membership_path(row.target_id, context)
    else
      admins_order_path(row.target_id || row.id, context)
    end
    admin_action_link label, url, icon: :eye, classes: "btn-sm btn-info"
  end

  def home_icon(name, classes = nil)
    render "layouts/admins/icon", name: name, icon_class: classes
  end

  def home_help(label, text)
    render "admins/shared/field_help", label: "查看#{label}统计口径", text: text
  end

  def home_all(path, label)
    link_to path, aria: { label: "查看全部#{label}" },
      class: "link-primary small fw-medium d-inline-flex align-items-center gap-1 text-nowrap text-decoration-none" do
      safe_join([ "查看全部", home_icon(:arrow, "icon-sm") ])
    end
  end

  def home_orders(focus)
    admins_orders_path(from: "dashboard", focus: focus)
  end

  def home_order_label(order)
    key = order.has_attribute?(:fulfillment_key) ? order.fulfillment_key : order.status
    Admins::OrdersHelper::FULFILLMENT_LABELS.fetch(key)
  end

  def home_kinds(keys)
    keys.select { |key| @kinds.key?(key) }
  end

  def home_count(keys = @kinds.keys)
    @tasks.slice(*keys).values.sum
  end

  def home_complaint_late
    count = @tasks["overdue"]
    return unless count.positive?

    link_to admins_tasks_path(desk: "complaint", delay: "overdue"),
      class: "link-danger d-inline-flex align-items-center gap-1 fw-semibold text-decoration-none" do
      safe_join([ home_icon(:clock, "icon-sm d-none d-sm-inline-block"), "其中 #{count} 件已超时", home_icon(:chevron_right, "icon-sm") ])
    end
  end

  def priority_description(row, group)
    if group == "missed"
      reason = if row.response_late && row.feedback_late
        "回应及反馈超时"
      else
        row.response_late ? "首次回应超时" : "反馈超时"
      end
      [ reason, "截止 #{Time.zone.parse(row.missed_at).strftime("%m-%d %H:%M")}" ]
    else
      label = { "checkin" => "提交", "late" => "签到", "absence" => "上报" }.fetch(row.task_status)
      [ Admins::FulfillmentTasks::ARRIVAL.fetch(row.task_status),
        "预约 #{row.scheduled_at.strftime("%m-%d %H:%M")} · #{label}于 #{Time.zone.parse(row.opened_at).strftime("%H:%M")}" ]
    end
  end
end
