module Appointments
  # The only editable slot here is the first one on a settled, untimed order.
  # A preview binds the operator and order version, never an availability grant.
  class Scheduling
    ACTIONS = { "appointment.time_set" => "补定服务时间" }.freeze
    Preview = Data.define(:start_at, :end_at, :person, :count, :ticket)
    class Duplicate < Catalog::Error
      attr_reader :ids

      def initialize(matches)
        @ids = matches.map { |other| other.fetch(:order_id) }
        super("该档案已有同一项目的重叠预约，需下单人确认后才能继续。")
      end
    end

    def self.waiting(scope)
      scope.where(status: "pending_confirmation", payment_status: %w[paid covered], refund_status: "none",
        scheduled_at: nil, taker_id: nil, priced: true, refunded: 0).where.not(checkout: nil).where(<<~SQL.squish)
        details#>>'{assignment,handoff}' = 'time' AND details->>'kind' IS DISTINCT FROM 'overtime'
        AND details#>'{assignment,hold}' IS NULL AND details#>'{assignment,status}' IS NULL
        AND details#>'{assignment,coordination}' IS NULL AND payment->>'issue' IS NULL
        AND checkout->>'choice' IN ('none', 'member', 'coupon')
      SQL
    end

    def self.preview(admin, id, version:, at:)
      unless at.is_a?(Time) && at.sec.zero? && at.subsec.zero?
        raise Catalog::Error, "请选择有效日期和开始时间"
      end
      run(admin, id, version) do |flow|
        flow.check!(at.in_time_zone)
      end
    end

    def self.confirm!(admin, id, version:, ticket:)
      run(admin, id, version) { |flow| flow.save!(ticket) }
    end

    def self.run(admin, id, version)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        original = scope.find(id)
        buyer = User.lock.find(original.user_id)
        patient = Patient.lock.find_by!(user_id: buyer.id, id: original.patient_id)
        row = scope.lock.find(id)
        unless row.lock_version == version && row.patient_id == patient.id && row.user_id == buyer.id &&
            waiting(scope).exists?(id: id)
          raise Catalog::Error, "订单已变化或不再需要补时间，请刷新原单"
        end
        raise Catalog::Error, "请先核实下单账号和家庭档案" unless buyer.status == "active" && !patient.deleted_at

        yield new(row, actor)
      end
    rescue ActiveRecord::LockWaitTimeout, ActiveRecord::StaleObjectError
      raise Catalog::Error, "订单或排班正在更新，请重新查询"
    end
    private_class_method :run, :new

    def initialize(order, actor)
      @order, @actor = order, actor
      @requested = order.details.dig("assignment", "requested_taker_id")
    end

    def check!(at)
      verify_original!
      Pricing.lock_rules!
      matches = Matching.for_order(@order, at, requested: @requested, exclusive: true, explain: true)
      raise Catalog::Error, "该时段没有合适的服务人员，请与下单人核对其他时间" if matches.people.empty?
      person = matches.people.first if @requested
      unless person&.user_id == @order.checkout["worker_user_id"]
        raise Catalog::Error, "原指定人员的账号已变化，需下单人重新确认"
      end
      raise Duplicate, matches.duplicates if matches.duplicates.any?

      ticket = verifier.generate([ @actor.id, @order.id, @order.lock_version, at.iso8601 ])
      Preview.new(at, at + @order.item.fetch("duration").minutes, (person.nickname.presence || "服务人员" if person), matches.people.size, ticket)
    end

    def save!(ticket)
      proof = verifier.verified(ticket) if ticket.is_a?(String)
      unless proof && proof.first(3) == [ @actor.id, @order.id, @order.lock_version ]
        raise Catalog::Error, "请重新查询本单的服务时间"
      end
      slot = check!(Time.zone.iso8601(proof.last))
      data = @order.details.deep_dup
      assignment = data.fetch("assignment")
      assignment["handoff"] = @requested ? "notify" : "dispatch"
      assignment["hold"] = Reservation.hold(slot.start_at, @order.item.fetch("duration")) if @requested
      @order.update!(scheduled_at: slot.start_at, details: data)
      Log.record!(source: "admin", actor: @actor, target: @order, category: "appointment", action: "appointment.time_set",
        details: { order_no: @order.order_no, before: "time", after: assignment["handoff"], taker_id: @requested,
          start_at: slot.start_at.iso8601, end_at: slot.end_at.iso8601 }.compact)
      @order
    end

    private

    def verifier = Rails.application.message_verifier("appointment-scheduling")

    def verify_original!
      order = @order
      unless order.location["type"] == "hospital" && (order.hospital_id || order.details["hospital_name"].present?)
        raise Catalog::Error, "服务地点不明确，请先核实医院和实际服务地区"
      end
      unless Reservation.verify!(order.order_no, order.user_id, :paid) && order.checkout["payable"] == order.payable &&
          order.checkout["price"] == order.item["price"] && order.checkout["item"] == order.item["code"]
        raise Marketing::Pending
      end
      settled = if order.payment_status == "paid"
        order.payable.positive? && order.payment_no.present? && order.payment["transaction_no"].present? &&
          order.payment["paid_cents"] == order.paid && order.payment["paid_at"] && Time.iso8601(order.payment["paid_at"]) == order.paid_at
      else
        !order.payment_no && order.paid.zero? && order.payment["covered_at"].present?
      end
      events = MarketingEvent.where(kind: "checkout", user_id: order.user_id, number: order.order_no)
      original = events.find_by(action: "confirm")
      unless settled && original&.facts&.dig("order_id") == order.id && original.result.slice(*order.checkout.keys) == order.checkout &&
          events.find_by(action: "settle")&.result&.dig("paid") == true
        raise Marketing::Pending
      end
    rescue Marketing::Pending, ArgumentError, TypeError
      raise Catalog::Error, "请先核实本单的收款和权益结清记录"
    end
  end
end
