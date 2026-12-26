module Appointments
  # A proposal has no calendar effect. The original order serializes the two
  # decisions, the buyer's purchase and the creation of exactly one hold.
  class Overtime
    ACTIONS = {
      "appointment.extra_refund_sent" => "提交加时退款", "appointment.extra_refund_checked" => "核查加时退款",
      "appointment.extra_refund_pending" => "加时退款处理中", "appointment.extra_refund_succeeded" => "确认加时退款成功",
      "appointment.extra_refund_failed" => "确认加时退款终止", "appointment.extra_reapplied" => "关联重提加时退款",
      "appointment.extra_restored" => "复核加时退款差异",
      "appointment.extra_refund" => "申请加时退款", "appointment.extra_approved" => "核准加时退款",
      "appointment.extra_rejected" => "驳回加时退款",
      "appointment.extra_problem" => "原服务待核实", "appointment.extra_proposed" => "提出加时", "appointment.extra_agreed" => "同意加时",
      "appointment.extra_declined" => "放弃加时", "appointment.extra_reserved" => "确认加时补款",
      "appointment.extra_paid" => "加时补款到账", "appointment.extra_closed" => "关闭加时补款",
      "appointment.extra_review" => "加时待核实", "appointment.extra_entered" => "进入加时段",
      "appointment.extra_ended" => "结束加时段", "appointment.extra_unused" => "核实加时未用",
      "appointment.extra_partial" => "核实加时部分履行", "appointment.extra_closing" => "申请关闭补款"
    }.freeze
    REVIEWS = %w[appointment.extra_unused appointment.extra_partial].freeze

    def self.record!(parent, action, actor: nil, row: nil, plan: nil, note: nil, refund: nil)
      plan ||= row ? row.checkout.fetch("agreement").fetch("plan") : {}
      info = { "action" => action, "at" => Time.current.iso8601(6), "actor" => actor&.class&.name,
        "actor_id" => actor&.id, "number" => row&.order_no, "minutes" => plan["minutes"], "cents" => plan["payable"],
        "note" => note }.compact
      if refund
        info = info.except("minutes", "cents").merge(refund.slice("refund_no", "requested_cents", "amount_cents", "suggested_cents"))
        info["step"] = refund["status"]
        info["issue"] = refund["issue"] if refund["issue"]
        info["cash"] = refund["payer_refund_cents"] if refund["status"] == "succeeded"
        info["differences"] = refund["follow_up"].keys if refund["follow_up"].present?
      end
      events = parent.details.fetch("overtime_events", []) + [ info ]
      parent.update!(details: parent.details.merge("overtime_events" => events))
      Completion.recheck!(parent.id) if parent.status == "pending_completion" || (!refund && parent.status == "completed")
      log = Log.record!(actor: actor, source: actor ? (actor.is_a?(Admin) ? "admin" : "user") : "system",
        category: "appointment", action: "appointment.#{action}", target: parent,
        details: info.slice("number", "minutes", "cents", "refund_no", "requested_cents", "suggested_cents",
          "amount_cents", "step", "issue", "cash", "differences").merge("order_no" => parent.order_no))
      AppointmentRefundNoticeWorker.enqueue_after_commit(log) if refund
      log
    end

    def initialize(session)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      @session = session
    end

    def preview(id, version:, minutes:)
      access(id, version) do |flow|
        plan = flow.rules.quote(minutes)
        plan.except("binding").merge("ticket" => flow.ticket(plan))
      end
    end

    def propose!(id, version:, minutes:, ticket:)
      access(id, version) do |flow|
        raise Catalog::Error, "请先处理原加时提议" if flow.proposal
        plan = flow.rules.quote(minutes)
        # Accept only the exact displayed units. A rounded preview is not consent.
        raise Catalog::Error, "请重新确认可购时长和补款" unless plan["minutes"] == minutes && flow.ticket(plan) == ticket
        proposal = { "key" => SecureRandom.hex(24), "plan" => plan, "from" => flow.role, flow.role => flow.signature }
        flow.parent.details["overtime_offer"] = proposal
        flow.record!("extra_proposed", plan: plan)
      end
    end

    def read(id)
      access(id, nil, read: true) do |flow|
        { version: flow.parent.lock_version, plan: flow.proposal&.dig("plan")&.except("binding"),
          from: flow.proposal&.dig("from"), approved: flow.agreed?, expected_end: flow.rules.ledger.expected_end,
          segments: flow.rules.ledger.rows.map { |r| { id: r.id, number: r.order_no, status: r.status,
            payment: r.payment_label_key, minutes: r.details["extra_minutes"], payable: r.payable } } }
      end
    end

    def agree!(id, version:)
      access(id, version) do |flow|
        raise Patients::Denied unless flow.proposal && flow.proposal["from"] != flow.role && !flow.agreed?
        plan = flow.recheck!
        flow.proposal[flow.role] = flow.signature
        flow.record!("extra_agreed", plan: plan)
      end
    end

    def decline!(id, version:)
      access(id, version) do |flow|
        raise Catalog::Error, "该提议已结束" unless flow.proposal
        flow.parent.details.delete("overtime_offer")
        flow.record!("extra_declined", plan: flow.proposal.fetch("plan"))
      end
    end

    def purchase!(id, version:)
      access(id, version) do |flow|
        raise Patients::Denied unless flow.role == "buyer" && flow.agreed?
        plan = flow.recheck!
        row = flow.create_supplement!(plan)
        flow.parent.details.delete("overtime_offer")
        flow.record!("extra_reserved", row: row)
        row.id
      end
    rescue ActiveRecord::RecordNotUnique
      raise Catalog::Error, "请刷新核对原补款记录"
    end

    def cancel_payment!(id, version:, segment:)
      access(id, version) do |flow|
        row = flow.rules.ledger.pending
        raise Patients::Denied unless flow.role == "buyer" && row && row.id == segment
        flow.rules.verify!(row)
        raise Catalog::Error, "请核实原支付结果" if PaymentReceiver::MANUAL.include?(row.payment["issue"])
        row.update!(payment: row.payment.merge("closing" => true))
        flow.record!("extra_closing", row: row)
      end
      PaymentSweep.check!(segment)
    end

    def enter!(id, version:, segment:)
      access(id, version) do |flow|
        row, plan = flow.service_segment!(segment)
        now = Time.current.floor(6)
        earlier = flow.rules.ledger.paid.take_while { |r| r.id != row.id }
        unless row.status == "scheduled" && now >= row.scheduled_at && now < Time.zone.iso8601(plan.fetch("end_at")) &&
            earlier.all? { |r| r.fulfillment["ended_at"] && !r.details["partial"] }
          raise Catalog::Error, "尚未进入该时段或前段履行待核实"
        end
        flow.rules.check_window!
        row.update!(status: "in_service", details: row.details.merge("fulfillment" => { "started_at" => now.iso8601(6) }))
        flow.record!("extra_entered", row: row)
      end
    end

    def finish!(id, version:, segment:)
      access(id, version) do |flow|
        row, plan = flow.service_segment!(segment)
        now = Time.current.floor(6)
        unless row.status == "in_service" && now > Time.zone.iso8601(row.fulfillment.fetch("started_at"))
          raise Catalog::Error, "请核实本段实际开始时间"
        end
        partial = now - Time.zone.iso8601(row.fulfillment["started_at"]) < plan.fetch("minutes").minutes
        row.update!(status: "pending_completion", details: row.details.merge("partial" => partial,
          "fulfillment" => row.fulfillment.merge("ended_at" => now.iso8601(6))))
        flow.record!("extra_ended", row: row)
      end
    end

    private

    def access(id, version, read: false)
      result = @session.transaction do |user, identity|
        scope = Order.appointments.where(id: Directory.id(id))
        scope = scope.where(user: user).or(scope.where(taker_id: Taker.live.where(user: user).select(:id)))
        raise Patients::Denied unless scope.exists?
        PaymentReceiver.locked(scope) do |parent|
          raise Catalog::Error, "原单已变化，请刷新" unless read || version == parent.lock_version
          rules = OvertimeRules.new(parent)
          role = user.id == parent.user_id ? "buyer" : "worker"
          raise Patients::Denied if role == "worker" && !InvitationAccess.verified?(identity, rules.person)
          begin
            yield Operation.new(parent, user, role, rules)
          rescue OvertimeRules::ExistingConflict => error
            if parent.details["overtime_problem"] != error.message
              parent.details["overtime_problem"] = error.message
              Overtime.record!(parent, "extra_problem", actor: user, note: error.message)
            end
            error
          end
        end
      end
      raise result if result.is_a?(OvertimeRules::ExistingConflict)
      result
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError
      raise Catalog::Error, "安排正在更新，请刷新"
    end

    class Operation
      attr_reader :parent, :actor, :role, :rules, :proposal

      def initialize(parent, actor, role, rules)
        @parent, @actor, @role, @rules = parent, actor, role, rules
        @proposal = parent.details["overtime_offer"]
      end

      def ticket(plan)
        Rails.application.message_verifier("appointment-extension").generate([ @parent.id, @parent.lock_version, @actor.id, plan ])
      end

      def signature = { "id" => @actor.id, "at" => Time.current.iso8601(6), "version" => @parent.lock_version }
      def agreed? = !!(@proposal && @proposal["buyer"] && @proposal["worker"])

      def recheck!
        plan = @proposal.fetch("plan")
        raise Catalog::Error, "加时安排已变化" unless @rules.quote(plan["minutes"]) == plan
        plan
      end

      def record!(action, **args)
        @parent.details.delete("overtime_problem") if action.in?(%w[extra_proposed extra_agreed extra_reserved extra_entered])
        Overtime.record!(@parent, action, actor: @actor, **args)
        @parent.lock_version
      end

      def service_segment!(segment)
        row = @rules.ledger.paid.find { |r| r.id == segment }
        raise Patients::Denied unless @role == "worker" && row && !row.payment_review? && row.refund_status == "none"
        [ row, @rules.verify!(row) ]
      end

      def create_supplement!(plan)
        now = Time.current.floor(6)
        terms = { "choice" => "overtime", "parent_id" => @parent.id, "worker_id" => @rules.person.id,
          "agreement" => @proposal, "confirmed_at" => now.iso8601(6), "fingerprint" => @proposal["key"],
          "payable" => plan["payable"], "commission" => @parent.checkout["commission"]&.slice("overtime_bps", "settle_days") }
        details = @parent.details.slice("contact").merge("source" => Order.origin_for(@parent.app), "kind" => "overtime",
          "parent_order_id" => @parent.id, "extra_minutes" => plan["minutes"], "extra_hold" => plan.slice("start_at", "end_at"))
        snapshot = @parent.snapshot.slice("location", "patient").merge("item" => { "code" => @parent.item["code"],
          "name" => @parent.item["name"], "price" => plan["payable"], "duration" => plan["minutes"] })
        Order.create!(user: @parent.user, app: @parent.app, patient: @parent.patient, service_id: @parent.service_id,
          area_id: @parent.area_id, hospital_id: @parent.hospital_id, order_no: BusinessNumber.generate(now),
          idempotency_key: "extra_#{@proposal['key']}", request_digest: Checkout.fingerprint(terms.to_json),
          status: "pending_payment", payment_status: "unpaid", refund_status: "none", priced: true,
          scheduled_at: Time.zone.iso8601(plan["start_at"]), expires_at: now + Directory.payment_minutes.minutes,
          payable: plan["payable"], checkout: terms, snapshot: snapshot, details: details)
      end
    end
    private_constant :Operation
  end
end
