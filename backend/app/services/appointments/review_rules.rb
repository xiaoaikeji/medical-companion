module Appointments
  class ReviewRules < ReviewSettings
    ACTION = "appointment.review_rules"
    DEFAULTS = { "submit_days" => 15, "edit_hours" => 24, "low_stars" => 3 }.freeze

    def self.snapshot
      values = read(Setting.lock("FOR SHARE").find_by(key: "reviews"))
      unless values.values.all? { |n| n.is_a?(Integer) && n.positive? } && values["low_stars"] <= 5
        raise Catalog::Error, "请核实评价设置"
      end
      values
    end
  end
end
