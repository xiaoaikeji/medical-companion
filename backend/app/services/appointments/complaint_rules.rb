module Appointments
  class ComplaintRules < ReviewSettings
    ACTION = "appointment.complaint_hours"
    DEFAULTS = { "respond_hours" => 24, "resolve_hours" => 72 }.freeze

    def self.snapshot(now)
      hours = read(Setting.lock("FOR SHARE").find_by(key: "reviews"))
      unless hours.values.all? { |h| h.is_a?(Integer) && h.positive? }
        raise Catalog::Error, "请核实投诉办理时限"
      end
      hours.merge("respond_by" => (now + hours["respond_hours"].hours).iso8601(6),
        "resolve_by" => (now + hours["resolve_hours"].hours).iso8601(6))
    end
  end
end
