module Appointments
  # A confirmed arrangement, not a payment or an assigned time, supplies the
  # clock. Snapshot only future offsets on the confirming log. Never scan old
  # appointments or infer timers from a previous order.
  class BookingReminder
    EVENT = "appointment.booking_reminder"
    SWITCH = "notice_booking_reminder"
    LEADS = "booking_leads"
    DEFAULTS = [ 1440, 60 ].freeze
    SOURCES = %w[appointment.ready appointment.change_applied].freeze

    def self.valid_leads?(minutes)
      minutes.is_a?(Array) && minutes.any? && minutes.all? { |n| n.is_a?(Integer) && n.positive? } && minutes.uniq == minutes
    end

    def self.leads(record = Setting.find_by(key: "notifications"))
      events = record ? record.settings.fetch("events", {}) : {}
      return unless events.is_a?(Hash)
      config = events.fetch(EVENT, {})
      return unless config.is_a?(Hash)
      history = Directory::Change.history(LEADS, record).order(id: :desc).first if record&.persisted?
      return DEFAULTS unless history || config.key?("lead_minutes")

      minutes = config["lead_minutes"]
      minutes if valid_leads?(minutes) && published?(history, LEADS, minutes)
    rescue ArgumentError, KeyError, TypeError
      nil
    end

    def self.snapshot(order)
      record = Setting.find_by(key: "notifications")
      config = record&.settings&.dig("events", EVENT)
      return {} unless config.is_a?(Hash) && config["enabled"] == true && confirmed?(order)

      switch = Directory::Change.history(SWITCH, record).order(id: :desc).first
      return {} unless published?(switch, SWITCH, true)

      minutes = leads(record)
      return {} unless minutes
      future = minutes.select { |n| n * 60 < order.scheduled_at - Time.current }
      return {} if future.empty?

      { "booking_reminder" => { "start_at" => order.scheduled_at.iso8601(6),
        "arrangement" => order.details.fetch("arrangement_revision", 0), "minutes" => future.sort.reverse, "switch" => switch.id } }
    rescue ArgumentError, KeyError, TypeError
      {}
    end

    def self.enqueue(source)
      plan = source.details["booking_reminder"]
      return unless plan && SOURCES.include?(source.action)

      ActiveRecord.after_all_transactions_commit do
        start = Time.zone.iso8601(plan.fetch("start_at"))
        plan.fetch("minutes").each do |lead|
          due = start - lead.minutes
          AppointmentReminderWorker.perform_at(due, source.id, lead) if due > Time.current
        rescue StandardError => error
          Rails.logger.warn("预约前提醒待核查 log_id=#{source.id} #{error.class}")
        end
      end
    end

    def self.publish(source_id, minutes)
      source = confirmation(source_id)
      return unless source

      Order.transaction do
        order = Order.appointments.lock.find_by(id: source.target_id)
        next unless order && due?(order, source, minutes)

        facts = fields(order, source, minutes)
        next unless sendable?(facts)
        event = Log.where(category: "appointment", action: EVENT, target_type: "Order", target_id: order.id, source: "job")
          .where("details ->> 'request_id' = ?", facts["request_id"]).order(:id).first
        event ||= Log.record!(category: "appointment", action: EVENT, source: "job", target: order, details: facts)
        BuyerNotice.new(order, event).queue if event.details == facts
      end
    end

    def self.current?(order, event)
      return false unless event.action == EVENT && event.source == "job" && event.category == "appointment" &&
        event.status == "success" && event.target_type == "Order" && event.target_id == order.id

      minutes = event.details["lead_minutes"]
      source = confirmation(event.details["source_log_id"])
      source.present? && due?(order, source, minutes) && event.details == fields(order, source, minutes)
    end

    # Once the next planned reminder is due, an earlier job must not send
    # alongside it. Already recorded failures retain their own follow-up.
    def self.sendable?(facts)
      Time.zone.iso8601(facts.fetch("send_until")).future?
    end

    def self.confirmed?(order)
      order.status == "scheduled" && Change.before_start?(order) && order.scheduled_at.future? &&
        PatientOrders.facts(order).eligible && Materials.state(order).in?(%w[ready none]) &&
        Taker.live.exists?(id: order.taker_id, user_id: order.assignment["taker_user_id"])
    end

    def self.confirmation(id)
      return unless id.is_a?(Integer)
      Log.find_by(id: id, category: "appointment", target_type: "Order", status: "success", action: SOURCES)
    end

    def self.due?(order, source, minutes)
      plan = source.details["booking_reminder"]
      return false unless order.id == source.target_id && confirmed?(order) && plan.is_a?(Hash) && plan["switch"].is_a?(Integer) &&
        source.details["order_no"] == order.order_no && source.details["attempt_no"] == order.assignment["attempt_no"] &&
        plan["arrangement"] == order.details.fetch("arrangement_revision", 0) && plan["start_at"] == order.scheduled_at.iso8601(6) &&
        valid_leads?(plan["minutes"]) && minutes.is_a?(Integer) && plan["minutes"].include?(minutes)
      due = order.scheduled_at - minutes.minutes
      return false unless source.created_at < due && due <= Time.current
      return false if Log.where(category: "appointment", target_type: "Order", target_id: order.id,
        status: "success", action: SOURCES).where("id > ?", source.id).exists?

      record = Setting.find_by(key: "notifications")
      record&.settings&.dig("events", EVENT, "enabled") == true &&
        Directory::Change.history(SWITCH, record).maximum(:id) == plan["switch"]
    rescue ArgumentError, KeyError, TypeError
      false
    end

    def self.fields(order, source, minutes)
      plan = source.details.fetch("booking_reminder")
      key = [ plan["arrangement"], plan["start_at"], minutes ].join("/")
      next_lead = plan.fetch("minutes").select { |n| n < minutes }.max || 0
      { "order_no" => order.order_no, "attempt_no" => order.assignment["attempt_no"], "request_id" => key,
        "send_until" => (order.scheduled_at - next_lead.minutes).iso8601(6),
        "source_log_id" => source.id, "lead_minutes" => minutes }
    end

    def self.published?(entry, key, value)
      entry&.actor_id && entry.details["after"] == { key => value } && entry.details["version"].is_a?(Integer) &&
        entry.details["version"].positive? && Time.iso8601(entry.details.fetch("effective_at")) <= Time.current
    end
    private_class_method :confirmed?, :confirmation, :due?, :fields, :published?
  end
end
