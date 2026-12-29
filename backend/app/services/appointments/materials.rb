module Appointments
  class Materials
    LABELS = { "unconfirmed" => "待核清单", "missing" => "待补材料", "consent" => "待逐项授权",
      "waiting" => "接单后授权", "ready" => "材料已齐", "none" => "无需材料" }.freeze
    ACTIONS = { "appointment.checklist" => "核定材料清单", "appointment.material_needed" => "待补材料或授权",
      "appointment.material_reminder" => "补交提醒待通知", "appointment.material_overdue" => "补交超时转客服",
      "appointment.ready" => "资料齐备，进入待服务" }.freeze
    REMINDER = "appointment.material_reminder"

    def self.open?(order)
      order.status.in?(%w[pending_confirmation scheduled]) && Dispatch.cleared?(order)
    end

    def self.needed?(order)
      order.details["materials"].present? || order.snapshot["requires_presence"] != true ||
        order.snapshot["required_documents"] != []
    end

    def self.current(order)
      data = order.details["materials"]
      data if data && data["scope"] == PatientOrders.facts(order).scope
    end

    def self.state(order)
      current(order)&.fetch("progress", nil) || (needed?(order) ? "unconfirmed" : "none")
    end

    def self.overdue?(order)
      data = current(order)
      data && data["progress"].in?(%w[missing consent]) && data["due_at"] && Time.zone.iso8601(data["due_at"]) <= Time.current
    end

    def self.waiting(rows)
      rows.where(status: "pending_confirmation", payment_status: %w[paid covered], refund_status: "none", refunded: 0,
        priced: true, completed_at: nil).where.not(checkout: nil).where(<<~SQL.squish)
          payment->>'issue' IS NULL AND details->>'kind' IS DISTINCT FROM 'overtime'
          AND details#>>'{fulfillment,ended_at}' IS NULL AND (
            details#>>'{materials,progress}' IN ('missing','consent') OR
            (details->'materials' IS NULL AND
              (snapshot->'required_documents' IS DISTINCT FROM '[]'::jsonb OR snapshot->>'requires_presence' IS DISTINCT FROM 'true'))
          )
        SQL
    end

    def self.confirm!(admin, id, version:, required:, to_view:)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        raise ActiveRecord::RecordNotFound unless scope.exists?(id: id)
        PaymentReceiver.locked(scope.where(id: id)) do |order|
          raise Catalog::Error, "订单已变化，请刷新后核对" unless order.lock_version == version && open?(order) && needed?(order)
          raise Catalog::Error, "请先核实下单账号和家庭档案" unless order.user.status == "active" && !order.patient.deleted_at
          Settlement.new(order).verify_settled!
          facts = PatientOrders.facts(order)
          raise Catalog::Error, "请重新核实本单安排" if order.taker_id && !order.invited?(facts.attempt_no) && !facts.eligible
          data = Patients::OrderAccess.requirements(facts, required: required, to_view: to_view)
          previous = current(order)
          if previous
            next if previous["required_documents"] == required && previous["view_documents"] == to_view
            # A removed item loses its grant; adding it back never restores it.
            if facts.eligible && previous["assignment"] == facts.assignment_key
              keep = Patients::OrderAccess.authorized(facts, order.patient) & to_view
              data.merge!("authorized_documents" => keep, "assignment" => facts.assignment_key,
                "revisions" => previous["revisions"].slice(*keep.map(&:to_s)))
            end
          end
          data["confirmed_at"] = Time.current.iso8601(6)
          minutes = Directory.booking.settings["material_minutes"]
          data["due_at"] = (Time.current + minutes.minutes).iso8601(6) if required.any? && minutes.is_a?(Integer) && minutes.positive?
          order.update!(details: order.details.merge("materials" => data))
          log!(order, "checklist", { "previous" => previous&.slice("required_documents", "view_documents"),
            "current" => data.slice("required_documents", "view_documents") }, actor)
          refresh!(order)
        end
      end
    end

    def self.for_owner(session, id)
      with_owner(session, id) do |order, data, person|
        { patient_id: person.id, name: person.name, version: order.lock_version, patient_version: person.lock_version,
          required: data.fetch("required_documents"), progress: data["progress"], due: data["due_at"],
          tails: data.fetch("required_documents").to_h { |type| [ type, person.document_tail(type) ] } }
      end
    end

    # Read the current checklist without fetching document values, refreshing
    # the order, recording a view or granting access to any document.
    def self.owner_progress(session, id)
      Patient.select(:id, *Patient::REVISIONS.values).scoping do
        with_owner(session, id) do |order, data, patient|
          fact = PatientOrders.facts(order)
          raise Patients::Denied if fact.assignment == "accepted" && !fact.eligible

          required, view, missing, pending, allowed = data.values_at("required_documents", "view_documents", "missing", "pending", "authorized_documents")
          unless [ required, view, missing, pending, allowed ].all? { |types| Patients::OrderAccess.types?(types) } &&
              (missing - required).empty? && (view - required).empty? && (allowed - view).empty? && (allowed & missing).empty?
            raise Catalog::Error, "请核实本单材料清单"
          end
          if data["confirmed_at"].blank?
            raise Patients::Denied unless required.empty? && fact.eligible &&
              order.snapshot["requires_presence"] == true && order.snapshot["required_documents"] == []
          end
          raise Patients::Denied if data["progress"] == "consent" && !fact.eligible || data["progress"] == "waiting" && fact.eligible
          if allowed.any?
            raise Patients::Denied unless fact.eligible && data["assignment"] == fact.assignment_key &&
              allowed.all? { |type| data.dig("revisions", type.to_s) == patient[Patient::REVISIONS.fetch(type)] }
          end
          raise Patients::Denied unless pending == view - allowed

          { version: order.lock_version, progress: data["progress"], required: required,
            missing: missing, pending: pending, due_at: data["due_at"] }
        end
      end
    end

    def self.supply!(session, id, version:, patient_version:, type:, value:)
      with_owner(session, id) do |order, data, person|
        raise Patients::Conflict, "本单材料已变化" unless order.lock_version == version && person.lock_version == patient_version
        raise Patients::Denied unless data.fetch("required_documents").include?(type) && value.is_a?(String) && value.present?

        Patients::Registry.new(session).update!(person.id, version: patient_version,
          values: { Patient::DOCUMENTS.fetch(type) => value })
        nil
      end
    end

    def self.with_owner(session, id)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |user|
        scope = Order.where(id: Directory.id(id), user_id: user.id)
        patient = Patient.active.lock.find_by!(id: scope.pick(:patient_id), user: user)
        order = scope.lock.find_by!(patient: patient)
        data = current(order)
        raise Patients::Denied unless open?(order) && data
        yield order, data, patient
      end
    end
    private_class_method :with_owner

    def self.accepted!(order)
      unless needed?(order)
        data = Patients::OrderAccess.requirements(PatientOrders.facts(order), required: [], to_view: [])
        order.update!(details: order.details.merge("materials" => data))
      end
      refresh!(order)
    end

    # Called under the account, patient and order locks. Only this order changes
    # state; neither a payment nor another dispatch is initiated here.
    def self.refresh!(order)
      data = current(order)&.deep_dup
      return unless data && open?(order)
      facts = PatientOrders.facts(order)
      patient = Patient.active.find_by!(user_id: order.user_id, id: order.patient_id)
      missing = data.fetch("required_documents").reject { |type| patient.public_send(Patient::DOCUMENTS.fetch(type)).present? }
      allowed = facts.eligible ? Patients::OrderAccess.authorized(facts, patient) : []
      pending = data.fetch("view_documents") - allowed
      progress = if data["required_documents"].empty?
        "none"
      elsif missing.any?
        "missing"
      elsif pending.any?
        facts.eligible ? "consent" : "waiting"
      else
        "ready"
      end
      changed = data.values_at("progress", "missing", "pending") != [ progress, missing, pending ]
      data.merge!("progress" => progress, "missing" => missing, "pending" => pending)
      if changed
        data.except!("overdue_at", "reminded_at")
        data["request_id"] = SecureRandom.hex(12)
      end
      before = order.status
      if facts.eligible
        order.status = progress.in?(%w[none ready]) ? "scheduled" : "pending_confirmation"
      end
      order.details = order.details.merge("materials" => data)
      order.save! if order.changed?
      log!(order, "ready") if order.status == "scheduled" && before != order.status
      if changed && progress.in?(%w[missing consent])
        log!(order, "material_needed", "request_id" => data["request_id"])
      end
    end

    def self.follow_up!
      failed = 0
      waiting(Order.all).where("details#>>'{materials,due_at}' IS NOT NULL AND details#>>'{materials,overdue_at}' IS NULL").find_each do |row|
        PaymentReceiver.locked(Order.where(id: row.id)) do |order|
          next unless open?(order) && current(order)
          refresh!(order)
          data = current(order)
          next unless data && data["progress"].in?(%w[missing consent]) && data["due_at"] && !data["overdue_at"]
          due = Time.zone.iso8601(data["due_at"])
          now = Time.current
          lead = reminder_minutes
          if due <= now
            tag, action = "overdue_at", "material_overdue"
          elsif !data["reminded_at"] && lead.is_a?(Integer) && lead.positive? && now >= due - lead.minutes
            tag, action = "reminded_at", "material_reminder"
          else
            next
          end
          order.update!(details: order.details.merge("materials" => data.merge(tag => now.iso8601(6))))
          log!(order, action, "request_id" => data["request_id"])
        end
      rescue StandardError => error
        failed += 1
        Rails.logger.warn("材料待复查 order_id=#{row.id} #{error.class}")
      end
      raise Catalog::Error, "有 #{failed} 笔材料待复查" if failed.positive?
    end

    def self.reminder_minutes
      Setting.find_by(key: "notifications")&.settings&.dig("events", REMINDER, "lead_minutes")
    end

    def self.log!(order, action, fields = {}, actor = nil)
      fields = fields.merge(BookingReminder.snapshot(order)) if action == "ready"
      log = Log.record!(source: actor ? "admin" : "system", actor: actor, category: "appointment",
        action: "appointment.#{action}", target: order, details: fields.merge("order_no" => order.order_no,
          "attempt_no" => order.assignment["attempt_no"]).compact)
      BookingReminder.enqueue(log) if fields["booking_reminder"]
      InvitationNotice.enqueue(log) if fields["request_id"]
    end
    private_class_method :log!
  end
end
