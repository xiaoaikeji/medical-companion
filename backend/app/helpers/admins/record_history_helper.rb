module Admins::RecordHistoryHelper
  SYSTEM_SOURCES = { "admin" => "管理员", "user" => "用户", "job" => "后台任务", "scheduler" => "调度",
    "webhook" => "渠道回调", "api" => "接口", "system" => "系统", "console" => "控制台" }.freeze

  def operation_log_title(log)
    if log.action == "membership.configure" && (change = log.details["level_change"]).is_a?(Hash)
      return "#{change['operation']}#{Memberships.label}等级 · #{change['title']}"
    end
    if log.directory_change? && log.target_type == "Hospital" && OperationLogDetails.campus(log)
      before = log.details["before"]
      return before.empty? ? "新增院区" : "修改院区" if before.is_a?(Hash)
    end
    log_action_name(log.action)
  end

  def operation_log_target(log)
    return log_subject_label(log.target_type, log.target_id) unless log.directory_change?

    case log.target_type
    when "Area" then @log_areas[log.target_id]&.full_path || "地区 ##{log.target_id}"
    when "Hospital" then "#{OperationLogDetails.campus(log) || '院区'} ##{log.target_id}"
    else Directory::Change::ACTIONS.fetch(log.action.delete_prefix("directory."))
    end
  end

  def system_record_summary(log)
    case log.action
    when "wechat_pay.gateway_error"
      Wechat::PaymentV3Client.diagnostic_details(log.details)[:reason] || "微信支付网关异常（历史详情已隐藏）"
    when "admin.create" then "控制台初始化管理员"
    end
  end

  def record_target_link(log)
    label = "查看业务记录"
    path = record_target_path(log)
    return unless path

    external = [ Appointments::Change, Appointments::Fulfillment, Appointments::Leave, Appointments::Overtime ]
      .any? { |flow| flow::ACTIONS.key?(log.action) }
    options = external ? { target: "_blank", rel: "noopener" } : {}
    link_to path, **options, class: "btn btn-sm btn-info text-nowrap" do
      safe_join([ render("layouts/admins/icon", name: :eye), label ])
    end
  end

  def record_target_path(log)
    id = log.target_id
    if log.category == "withdrawal" && log.target_type == "Withdrawal" && user_access.withdrawals.exists?(id)
      return admins_withdrawals_path(record: id, from_log: log.id, back: @list_context)
    end
    if log.action == Appointments::ReviewRules::ACTION && Directory::Change.manage?(user_access, current_admin)
      return admins_review_settings_path
    end
    if log.action == Appointments::ComplaintRules::ACTION && Directory::Change.manage?(user_access, current_admin)
      return admins_complaint_settings_path
    end
    return admins_commission_settings_path if log.action == CommissionSettings::ACTION && CommissionSettings.allowed?(user_access, current_admin)
    return admins_withdrawal_settings_path if log.action == Withdrawals::Rules::ACTION && user_access.manage_withdrawals?
    if log.action == "plan.refund" && log.details["card_action"] && Marketing.log_scope("plan", current_admin, user_access).exists?(log.id)
      sale = PassPurchase.where(user_id: id, app_id: user_access.apps.select(:id)).find_by(number: log.details["number"])
      if sale && user_access.users.exists?(sale.pass_card&.holder_id)
        return admins_benefit_path("plan", sale, anchor: "pass-refund-#{log.details['refund_no']}")
      end
    end
    if log.category == "membership" && Memberships.log_scope(current_admin, user_access).exists?(log.id)
      if log.action == "membership.fee"
        row = MembershipRecord.fees.where(app_id: user_access.apps.select(:id)).find_by(user_id: id,
          id: log.details["record_id"], number: log.details["number"])
        return admins_user_membership_path(id, fee_id: row.id, anchor: "fee-#{row.id}") if row
        return
      end
      return admins_membership_levels_path if log.target_type == "Setting" && log.details["level_change"]

      return log.target_type == "Setting" ? admins_membership_settings_path : admins_user_membership_path(id)
    end
    case log.target_type
    when "Patient"
      if user_access.global_admin? && log.category == "patients" && (owner = Patient.active.where(id: id).pick(:user_id))
        admins_user_patient_path(owner, id, from_log: log.id, back: @list_context)
      end
    when "Order"
      if Appointments::Reviews::ACTIONS.key?(log.action) && user_access.coordinate_orders? &&
          user_access.orders.appointments.exists?(id) && Review.exists?(id: Directory.id(log.details["review_id"]), order_id: id)
        return admins_order_path(id, anchor: "review-#{log.details['review_id']}", review_log: log.id, back: @list_context)
      end
      if Appointments::Complaint::ACTIONS.key?(log.action) && user_access.coordinate_orders? &&
          user_access.orders.appointments.exists?(id) && BusinessNumber::FORMAT.match?(log.details["complaint_no"].to_s)
        return admins_order_path(id, anchor: "complaint-#{log.details['complaint_no']}", complaint_log: log.id, back: @list_context)
      end
      if Appointments::Compensation::ACTIONS.key?(log.action) && user_access.coordinate_orders? && user_access.orders.appointments.exists?(id)
        return admins_order_path(id, anchor: "compensation")
      end
      if Appointments::CommissionSettlement::ACTIONS.key?(log.action) && user_access.orders.appointments.exists?(id)
        segment = log.details["segment_id"]
        return unless !segment || user_access.orders.for_parents(id).exists?(id: segment)
        if Appointments::CommissionRecovery::ACTIONS.key?(log.action)
          return admins_order_path(id, anchor: "recovery-#{segment || id}") if user_access.coordinate_orders?
          return
        end
        return admins_order_path(id, anchor: segment ? "extra-#{segment}" : "completion")
      end
      if Appointments::PassReturn::ACTIONS.key?(log.action) && user_access.orders.appointments.exists?(id)
        return admins_order_path(id, anchor: "pass-returns")
      end
      if Appointments::BenefitRequest::ACTIONS.key?(log.action) && user_access.orders.appointments.exists?(id)
        return admins_order_path(id, anchor: "benefit-reviews")
      end
      if (Appointments::ServiceRefund::ACTIONS.key?(log.action) || (Appointments::Cancellation::ACTIONS.key?(log.action) && log.details["kind"] == "service")) && user_access.orders.appointments.exists?(id)
        number = log.details["refund_no"]
        anchor = log.action != "appointment.service_refund" && number.is_a?(String) && Payments::NUMBER.match?(number) ? "service-refund-#{number}" : "service-refunds"
        return admins_order_path(id, anchor: anchor)
      end
      if Appointments::Cancellation::ACTIONS.key?(log.action) && user_access.orders.appointments.exists?(id)
        return admins_order_path(id, anchor: "cancellation")
      end
      if Appointments::Completion::ACTIONS.key?(log.action) && user_access.orders.appointments.exists?(id)
        return admins_order_path(id, anchor: "completion")
      end
      if Appointments::Overtime::ACTIONS.key?(log.action) && user_access.orders.appointments.exists?(id)
        number = log.details["refund_no"]
        anchor = number.is_a?(String) && Payments::NUMBER.match?(number) ? "extra-refund-#{number}" : "overtime"
        return admins_order_path(id, anchor: anchor)
      end
      if (Appointments::Change::ACTIONS.key?(log.action) || Appointments::Fulfillment::ACTIONS.key?(log.action)) && user_access.orders.exists?(id)
        admins_order_path(id, anchor: Appointments::Fulfillment::ACTIONS.key?(log.action) ? "fulfillment" : "change")
      end
    when "Taker"
      if Appointments::Leave::ACTIONS.key?(log.action) && Appointments::Leave.permitted?(user_access) &&
          Taker.find_by(id: id)&.schedule&.fetch("leaves", [])&.any? { |row| row["no"] == log.details["no"] }
        return admins_leave_path("#{id}-#{log.details['no']}")
      end
      if TakerChange.logs(current_admin, user_access).exists?(log.id) && Taker.live.exists?(id)
        admins_taker_path(id, from_log: log.id, back: @list_context)
      end
    when "User"
      if log.action == "points.adjust" && Points.access(current_admin, user_access).include?(:read) && user_access.users.exists?(id)
        admins_user_points_path(id)
      end
    when "GroupNoticeTemplate" then edit_admins_group_notice_path(id) if user_access.global_admin? && GroupNoticeTemplate.exists?(id)
    when "Notification" then admins_notification_path(id) if user_access.global_admin? && Notification.exists?(id)
    when "App" then admins_app_path(id) if user_access.global_admin? && App.exists?(id)
    when "Setting"
      return admins_point_settings_path if log.action == "points.configure" && Points.access(current_admin, user_access).include?(:configure)
      return unless user_access.global_admin? && Setting.exists?(id)
      case log.action
      when "storage_settings.update", "storage_settings.refresh" then edit_admins_system_settings_storage_path
      when "appearance.update" then edit_admins_system_settings_appearance_path
      when "wechat_pay.update" then edit_admins_system_settings_wechat_pay_path
      when "organization.update" then edit_admins_system_settings_organization_path
      when "contact.update" then edit_admins_system_settings_contact_path
      when "map_settings.update" then edit_admins_system_settings_map_path
      when "wechat.notification_settings" then edit_admins_system_settings_wecom_notifications_path
      when "app.user_sharing" then edit_admins_user_sharing_path
      end
    when "Admin"
      return if log.action == "personal_appearance.update"
      return edit_admins_account_path if log.action == "admin.password" && id == current_admin.id
      edit_admins_administrator_path(id) if user_access.global_admin? && Admin.exists?(id)
    when "Link" then edit_admins_page_link_path(id) if user_access.global_admin? && Link.exists?(id)
    when "Poster" then edit_admins_poster_path(id) if user_access.global_admin? && Poster.exists?(id)
    end
  end
end
