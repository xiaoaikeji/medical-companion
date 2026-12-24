module Appointments
  # Only coordinates an unpaid original request. An arrangement is not a
  # dispatch, a reservation, a final quote or permission to charge the buyer.
  class Coordination
    class Stale < Catalog::Error; end
    STATES = { "waiting" => "待提出方案", "proposed" => "待通知下单人", "notified" => "待下单人答复",
      "reselect" => "待重新安排", "agreed" => "已选安排，待核价", "checkout" => "已确认方案", "cancelled" => "用户取消",
      "declined" => "用户拒绝", "unable" => "无法安排", "expired" => "超时关闭" }.freeze
    CLOSED = %w[cancelled declined unable expired].freeze
    ACTIONS = STATES.except("waiting").transform_keys { |s| "appointment.#{s}" }.merge(
      "appointment.proposed" => "提出协调方案", "appointment.notified" => "下单人查看方案",
      "appointment.reselect" => "申请重新安排", "appointment.agreed" => "选择协调安排",
      "appointment.checkout" => "确认预约费用与权益", "appointment.record" => "提交预约").freeze
    Choice = Data.define(:label, :ticket)
    Offer = Data.define(:version, :taker_id, :nickname, :start_at, :price, :difference, :amount_due, :reply_due_at, :duplicates)

    def self.open?(order)
      order.status == "coordinating" && order.payment_status == "unpaid" && !order.priced? &&
        order.paid.zero? && !order.taker_id && !order.details.dig("assignment", "hold")
    end

    def self.deadline(order)
      value = order.coordination["reply_due_at"] if order.coordination["state"] == "notified"
      Time.zone.iso8601(value) if value
    end

    def self.minutes!
      value = Setting.lock("FOR SHARE").find_by(key: "booking")&.settings&.fetch("reply_minutes", nil)
      return value if value.is_a?(Integer) && value.between?(1, 2**31 - 1)

      raise Catalog::Error, "请联系运营在预约设置中配置协调答复时限"
    end

    def self.expire!(id, version:)
      Order.uncached do
        Order.transaction(requires_new: true) do
          row = Order.find_by(id: id)
          next unless row && open?(row)
          flow = new(Order.all, row.id, version)
          next unless flow.due?
          flow.expire_if_due!
        end
      end
    rescue Stale
      false
    end

    def initialize(scope, id, version)
      original = scope.find(id)
      @patient = Patient.active.lock.find_by!(user_id: original.user_id, id: original.patient_id)
      @order = scope.lock.find(id)
      stale! unless @order.lock_version == version && @order.patient_id == @patient.id && Coordination.open?(@order)
      @plan = @order.coordination
      @state = @plan.fetch("state", "waiting")
      stale! unless @state.in?(%w[waiting proposed notified reselect agreed])
    end

    def due?
      due = Coordination.deadline(@order)
      due && Time.current >= due
    end

    def expire_if_due!
      return unless due?
      available = begin
        proposed_match!
        true
      rescue Matching::Conflict, ServiceBooking::Unavailable
        false
      end
      save!("expired", nil, { "available" => available })
    end

    def choices(admin, start)
      editable!
      check_buyer!
      minutes = Coordination.minutes!
      matches = Matching.for_order(@order, start)
      editable!
      matches.people.map do |person|
        token = verifier.generate(proof(admin, start, minutes, person, matches), purpose: "proposal")
        Choice.new("#{person.nickname} · ##{person.id}", token)
      end
    end

    def propose!(admin, ticket)
      editable!
      check_buyer!
      payload = verifier.verified(ticket, purpose: "proposal") if ticket.is_a?(String)
      stale! unless payload.is_a?(Array)
      start = Time.zone.at(payload.fetch(3))
      minutes = Coordination.minutes!
      matches = Matching.for_order(@order, start, requested: payload.fetch(5))
      person = matches.people.first
      stale! unless payload == proof(admin, start, minutes, person, matches)
      editable!
      save!("proposed", admin, { "taker_id" => person.id, "taker_user_id" => person.user_id, "start_at" => start.iso8601,
        "reply_minutes" => minutes, "note" => "原时段无人可接，保留原项目售价" }, replace: true)
    end

    def unable!(admin)
      editable!
      save!("unable", admin)
    end

    # There is no delivery callback yet. Only verified receipt in the buyer's
    # original order starts the reply window. Opening a staff page never does.
    def receive!(buyer)
      stale! unless @state.in?(%w[proposed notified]) && !due?
      matches = proposed_match!
      if @state == "proposed"
        minutes = Coordination.minutes!
        stale! if minutes != @plan["reply_minutes"]
        now = Time.current
        deadline = [ now + minutes.minutes, start_at ].min
        stale! unless deadline > now
        save!("notified", buyer, { "notified_at" => now.iso8601(6), "reply_due_at" => deadline.iso8601(6) })
      end
      stale! if due?
      Offer.new(@order.lock_version, @plan.fetch("taker_id"), matches.people.first.nickname, start_at,
        @order.item.fetch("price"), 0, nil, Coordination.deadline(@order), matches.duplicates)
    end

    def respond!(buyer, decision, duplicates)
      stale! if due?
      case decision
      when :cancel
        save!("cancelled", buyer)
      when :decline, :reselect
        stale! unless @state.in?(%w[proposed notified agreed])
        save!(decision == :reselect ? "reselect" : "declined", buyer)
      when :agree
        stale! unless @state == "notified"
        current = proposed_match!.duplicates
        unless current == duplicates
          raise Matching::Conflict, "已有重叠预约，请查看原单后重新确认"
        end
        stale! if due?
        save!("agreed", buyer, { "confirmed_at" => Time.current.iso8601(6), "confirmed_duplicates" => current })
      else raise Patients::Denied
      end
    end

    private

    def check_buyer!
      account = User.lock("FOR SHARE NOWAIT").find(@order.user_id)
      raise Catalog::Error, "下单账号已停用，暂时不能提出方案" unless account.status == "active"
    rescue ActiveRecord::LockWaitTimeout
      raise Catalog::Error, "下单账号正在更新，请稍后重试"
    end

    def editable!
      stale! unless @state.in?(%w[waiting proposed notified reselect]) && !due?
    end

    def stale! = raise(Stale, "协调进度已变化或已到期，请刷新原单")
    def start_at = Time.zone.iso8601(@plan.fetch("start_at"))
    def verifier = Rails.application.message_verifier("appointment-coordination")

    def proposed_match!
      id = Directory.id(@plan.fetch("taker_id"))
      stale! unless id
      matches = Matching.for_order(@order, start_at, requested: id)
      raise Matching::Conflict, "人员账号已变化，请重新安排" unless matches.people.first.user_id == @plan["taker_user_id"]
      matches
    end

    def proof(admin, start, minutes, person, matches)
      facts = [ person.user_id, @patient.lock_version, matches.terms["version"],
        matches.duplicates.map { |d| d.values_at(:order_id, :version) } ]
      [ admin.id, @order.id, @order.lock_version, start.to_i, minutes, person.id, Digest::SHA256.hexdigest(facts.to_json) ]
    end

    def save!(state, actor, changes = {}, replace: false)
      now = Time.current
      plan = (replace ? {} : @plan).merge(changes, "state" => state, "updated_at" => now.iso8601(6))
      plan = plan.except("reply_due_at") unless state == "notified"
      data = @order.details.deep_dup
      data.fetch("assignment")["coordination"] = plan
      @order.assign_attributes(status: "cancelled", payment_status: "closed") if CLOSED.include?(state)
      @order.update!(details: data)
      log = plan.slice("taker_id", "start_at", "reply_due_at", "available").merge(
        "order_no" => @order.order_no, "before" => @state, "after" => state, "version" => @order.lock_version)
      log["reply_due_at"] = @plan["reply_due_at"] if @state == "notified" && !replace
      source = actor.is_a?(Admin) ? "admin" : (actor ? "user" : "job")
      Log.record!(source: source, actor: actor, target: @order, category: "appointment", action: "appointment.#{state}", details: log)
      @order
    end

    private_class_method :new

    def self.staff(admin, id, version, &block)
      raise Patients::Denied unless admin.is_a?(Admin) && admin.persisted?
      Order.uncached do
        Order.transaction(requires_new: true) do
          actor = Admin.lock("FOR SHARE").find(admin.id)
          Setting.lock("FOR SHARE").find_by!(key: "admin_user_access:#{actor.id}")
          access = Admins::UserAccess.new(actor)
          raise Patients::Denied unless access.coordinate_orders?
          flow = new(access.orders, id, version)
          block.call(flow, actor)
        end
      end
    end
    private_class_method :staff

    def self.options(admin, id, version:, at:)
      raise Catalog::Error, "请核对方案时间" unless at.is_a?(Time) && at.sec.zero? && at.subsec.zero?
      staff(admin, id, version) { |flow, actor| flow.choices(actor, at) }
    end

    def self.propose!(admin, id, version:, ticket:)
      staff(admin, id, version) { |flow, actor| flow.propose!(actor, ticket) }
    end

    def self.unable!(admin, id, version:)
      staff(admin, id, version) { |flow, actor| flow.unable!(actor) }
    end

    def self.receive!(session, id, version:)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |buyer, _|
        new(Order.where(user: buyer), id, version).receive!(buyer)
      end
    end

    def self.respond!(session, id, version:, decision:, confirmed_duplicates: [])
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |buyer, _|
        new(Order.where(user: buyer), id, version).respond!(buyer, decision, confirmed_duplicates)
      end
    end
  end
end
