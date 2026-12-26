module Appointments
  class Dispatch
    ACTIONS = { "appointment.accepted" => "本人接单", "appointment.declined" => "本人拒接", "appointment.invited" => "发出接单邀请", "appointment.withdrawn" => "撤回接单邀请",
      "appointment.timed_out" => "接单超时撤回", "appointment.dispatch_review" => "派单转客服核实" }.freeze
    HISTORY = ACTIONS.merge(Materials::ACTIONS).freeze
    REASONS = { "unavailable" => "服务人员临时无法承接", "mistake" => "邀请有误", "verify" => "需重新核实安排" }.freeze
    DECLINES = { "time" => "时间不合适", "travel" => "往返不便", "personal" => "个人原因", "other" => "其他原因" }.freeze
    RESULTS = REASONS.merge(DECLINES).merge("timeout" => "超过接单时限", "changed" => "原安排未通过复核").freeze
    KINDS = { "direct" => "系统直邀", "manual" => "客服派单", "confirmed" => "下单人确认改派" }.freeze
    Candidate = Data.define(:id, :name, :area, :exact, :minutes, :ticket)
    class Review < Catalog::Error; end

    # Only a new, explicit handoff can start automatic work. In particular, a
    # scan must never turn old "notify" rows into unsolicited invitations.
    def self.queue(order, assignment)
      return unless assignment["handoff"] == "notify"

      assignment["direct_pending"] = true
      id = order.id
      ActiveRecord.after_all_transactions_commit do
        AppointmentDispatchWorker.perform_async(id)
      rescue StandardError => error
        Rails.logger.warn("派单待定时复查 order_id=#{id} #{error.class}")
      end
    end

    def self.direct!(id)
      PaymentReceiver.locked(Order.where(id: id)) do |order|
        assignment = order.assignment
        next unless assignment["direct_pending"] == true && assignment["handoff"] == "notify" &&
          order.taker_id.nil? && !assignment["status"] && settled?(order)

        flow = new(order)
        begin
          flow.direct!
        rescue Review, Matching::Conflict, ServiceBooking::Unavailable => error
          flow.review!(error)
        end
      end
    end

    def self.settled?(order)
      order.status == "pending_confirmation" && order.scheduled_at && cleared?(order)
    end

    def self.cleared?(order)
      !order.completed_at && !order.details.dig("fulfillment", "ended_at") && order.priced? && order.checkout &&
        order.payment_status.in?(%w[paid covered]) && !order.payment["issue"] && order.refund_status == "none" &&
        order.refunded.zero? && order.details["kind"] != "overtime"
    end

    def self.manual?(order)
      data = order.assignment
      settled?(order) && order.taker_id.nil? && data["handoff"] == "dispatch" &&
        !data["requested_taker_id"] && !data["coordination"] && !data["hold"] && !data["direct_pending"] &&
        !order.checkout["worker_user_id"] && (data["status"].nil? || data["status"].in?(%w[withdrawn declined]))
    end

    # Only a newly confirmed arrangement can issue a replacement invitation.
    def self.reinvite!(order, buyer, person)
      plan = order.details.fetch("change")
      unless order.persisted? && !order.changed? && Order.lock.exists?(id: order.id, lock_version: order.lock_version) &&
          Log.exists?(category: "appointment", target_type: "Order", target_id: order.id, action: "appointment.change_applied",
            actor_type: "User", actor_id: order.user_id, source: "user") &&
          buyer == order.user && plan["state"] == "applied" && plan["taker_id"] == person.id &&
          plan["user_id"] == person.user_id && plan["at"] == order.scheduled_at.iso8601 &&
          order.taker_id.nil? && order.assignment["handoff"] == "replace"
        raise Patients::Denied
      end
      new(order, buyer).issue_replacement!(person)
    end

    def self.candidates(admin, id, version:)
      staff(admin, id, version) { |flow| flow.candidates }
    end

    def self.invite!(admin, id, version:, ticket:)
      staff(admin, id, version) { |flow| flow.invite!(ticket) }
    end

    def self.withdraw!(admin, id, version:, attempt:, reason:)
      staff(admin, id, version) { |flow| flow.withdraw!(attempt, reason) }
    end

    def self.respond!(session, id:, attempt:, version:, answer:, reason: nil)
      InvitationAccess.with_invitation(session, id, attempt, write: true) do |order, person|
        raise Patients::Conflict, "邀请已变化，请重新打开" unless order.lock_version == version
        flow = new(order, person.user)
        case answer
        when :accept then flow.accept!(person, attempt)
        when :decline then flow.decline!(person, attempt, reason)
        else raise Patients::Denied
        end
        { attempt: attempt, result: order.assignment["status"], version: order.lock_version }
      end
    end

    def self.statistics(scope, person)
      outcomes = Log.where(category: "appointment", status: "success", target_type: "Order", target_id: scope.select(:id),
        action: %w[appointment.accepted appointment.declined appointment.timed_out])
        .where("details->>'taker_id' = ? AND details->>'attempt_no' IS NOT NULL", person.id.to_s)
        .group(:action).distinct.count("details->>'attempt_no'")
      accepted, declined, expired = %w[accepted declined timed_out].map { |key| outcomes.fetch("appointment.#{key}", 0) }
      total = accepted + declined + expired
      { accepted: accepted, declined: declined, expired: expired, rate: (100.0 * declined / total if total.positive?) }
    end

    def self.expire!(id, attempt)
      Order.transaction do
        order = Order.lock.find_by(id: id)
        next unless order&.invited?(attempt) && order.invitation_due <= Time.current

        new(order).withdraw!(attempt, "timeout")
      end
    end

    def self.staff(admin, id, version)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        raise ActiveRecord::RecordNotFound unless scope.exists?(id: id)
        PaymentReceiver.locked(scope.where(id: id)) do |order|
          raise Catalog::Error, "订单已变化，请刷新后再办理" unless version == order.lock_version
          yield new(order, actor)
        end
      end
    rescue ActiveRecord::StaleObjectError, ActiveRecord::LockWaitTimeout
      raise Catalog::Error, "订单或排班正在更新，请重新核对"
    end
    private_class_method :staff, :new

    def initialize(order, actor = nil)
      @order, @actor = order, actor
      @data = order.assignment.deep_dup
    end

    def candidates
      manual!
      matches = check!
      exact = matches.area.id
      areas = matches.area.lineage
      minutes = Directory.accept_minutes
      matches.people.map do |person|
        covered = person.area_ids.presence || [ person.area_id ]
        area = areas.reverse.find { |node| covered.include?(node.id) }
        Candidate.new(person.id, person.nickname, area.name, area.id == exact, minutes, verifier.generate(proof(person, minutes)))
      end.sort_by { |person| [ person.exact ? 0 : 1, person.id ] }
    end

    def invite!(ticket)
      manual!
      signed = verifier.verified(ticket) if ticket.is_a?(String)
      raise Catalog::Error, "请重新选择可接人员" unless signed.is_a?(Array) && signed.first(3) == context
      person = check!(signed[3]).people.first
      raise Catalog::Error, "人员信息或接单时限已变化，请重新查询" unless person && proof(person, Directory.accept_minutes) == signed

      issue!(person, "manual")
    end

    def issue_replacement!(person) = issue!(person, "confirmed")

    def direct!
      id = @order.coordination["taker_id"] || @data["requested_taker_id"]
      account = @order.coordination["taker_user_id"] || @order.checkout["worker_user_id"]
      raise Review, "原指定人员或时段待核实" unless id && account && @data.dig("hold", "status") == "held"
      person = check!(id).people.first
      raise Review, "原指定人员的账号已变化" unless person && person.user_id == account
      hold = Reservation.hold(@order.scheduled_at, @order.item.fetch("duration"))
      raise Review, "原单时段待核实" unless @data["hold"].slice(*hold.keys) == hold

      issue!(person, "direct")
    end

    def review!(error)
      @data.delete("direct_pending")
      @data["handoff"] = "review"
      @data["review_reason"] = error.message
      persist!(nil, "dispatch_review", "reason" => "changed")
    end

    def accept!(person, attempt)
      check!(person.id)
      raise Patients::Denied unless @order.active_invitation?(attempt) && @order.scheduled_at > Time.current

      @data.merge!("status" => "accepted", "accepted_at" => Time.current.iso8601(6),
        "accepted_scope" => PatientOrders.facts(@order).assignment_key)
      persist!(person, "accepted", facts(person.id))
      Materials.accepted!(@order)
    end

    def decline!(person, attempt, reason)
      raise Catalog::Error, "请选择拒接原因" unless DECLINES.key?(reason)
      raise Patients::Denied unless @order.active_invitation?(attempt)

      end_round!(person, "declined", reason)
    end

    def withdraw!(attempt, reason)
      raise Catalog::Error, "本轮邀请已失效" unless @order.invited?(attempt)
      person = Taker.lock.find(@order.taker_id)
      now = Time.current
      if @actor
        raise Catalog::Error, "请先核实订单及付款状态" unless Dispatch.settled?(@order)
        raise Catalog::Error, "接单已超时，请刷新查看" if @order.invitation_due <= now
        raise Catalog::Error, "请选择撤回原因" unless REASONS.key?(reason)
      elsif @order.invitation_due > now
        return
      end

      end_round!(person, @actor ? "withdrawn" : "timed_out", reason)
    end

    private

    def end_round!(person, action, reason)
      @data.merge!("status" => action == "declined" ? "declined" : "withdrawn", "reason" => reason, "ended_at" => Time.current.iso8601(6),
        "handoff" => @data["kind"] == "manual" ? "dispatch" : "review")
      @data.except!("taker_user_id", "invited_taker_id")
      @data["previous_taker_id"] = person.id
      persist!(nil, action, facts(person.id).merge("reason" => reason))
    end

    def manual!
      raise Catalog::Error, "当前订单不能人工派单" unless Dispatch.manual?(@order)
    end

    def check!(id = nil)
      raise Review, "请核实下单账号和家庭档案" unless @order.user.status == "active" && !@order.patient.deleted_at
      Pricing.lock_rules!
      begin
        Settlement.new(@order).verify_settled!
      rescue Catalog::Error => error
        raise Review, error.message
      end
      raise Review, "预约时间已过" unless @order.scheduled_at > Time.current
      Matching.for_order(@order, @order.scheduled_at, requested: id, exclusive: id.present?,
        redemption: @order.checkout["choice"] == "card", explain: true, dispatch: true)
    end

    def verifier = Rails.application.message_verifier("appointment-invitation")
    def context = [ @actor.id, @order.id, @order.lock_version ]
    def proof(person, minutes) = [ *context, person.id, minutes, Digest::SHA256.hexdigest([ person.user_id, person.nickname ].to_json) ]

    def issue!(person, kind)
      minutes = Directory.accept_minutes
      now = Time.current.floor(6)
      raise Review, "预约时间已过" unless @order.scheduled_at > now
      @data.except!("direct_pending", "reason", "ended_at", "review_reason")
      @data.merge!("kind" => kind, "status" => "invited", "attempt_no" => BusinessNumber.generate(now),
        "invited_at" => now.iso8601(6), "deadline" => (now + minutes.minutes).iso8601(6),
        "accept_minutes" => minutes, "invited_taker_id" => person.id, "taker_user_id" => person.user_id)
      @data.except!("handoff", "previous_taker_id")
      @data["hold"]["status"] = "converted" if kind == "direct"
      persist!(person, "invited", facts(person.id))
    end

    def facts(id)
      @data.slice("attempt_no", "kind", "invited_at", "deadline", "accept_minutes").merge("taker_id" => id)
    end

    def persist!(person, action, fields)
      details = @order.details.merge("assignment" => @data)
      # The customer can only confirm against the round they actually saw.
      # The original proposal remains in the history for the desk to recheck.
      if details.dig("change", "state").in?(%w[proposed received])
        details["change"] = details.fetch("change").except("due").merge("state" => "review")
      end
      @order.update!(taker: person, details: details)
      source = @actor.is_a?(User) ? "user" : (@actor ? "admin" : "system")
      log = Log.record!(source: source, actor: @actor, category: "appointment", target: @order,
        action: "appointment.#{action}", details: fields.merge("order_no" => @order.order_no))
      if action == "timed_out"
        DispatchGroupNotice.publish(@order, log)
      else
        InvitationNotice.enqueue(log)
      end
      @order
    end
  end
end
