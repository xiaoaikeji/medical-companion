class TakerSchedule
  class Invalid < StandardError; end
  DAYS = %w[周一 周二 周三 周四 周五 周六 周日].freeze
  TIME = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/

  def self.date(value)
    Date.iso8601(value) if value.is_a?(String) && value.match?(/\A[1-9]\d{3}-\d\d-\d\d\z/)
  rescue Date::Error
    nil
  end

  def self.label(key)
    key.size == 1 ? "每#{DAYS.fetch(key.to_i - 1)}" : key
  end

  def self.period(key)
    return "weekly" if key.is_a?(String) && key.match?(/\A[1-7]\z/)
    return "dates" if date(key)

    raise Invalid, "请选择有效的星期或日期"
  end

  def self.describe(slots, names)
    return "未设置" if slots.nil?
    return "全天休息" if slots.empty?

    slots.map do |slot|
      allowed = slot["service_ids"]&.map { |id| names.fetch(id, "项目 ##{id}（失效）") }
      "#{slot['start']}–#{slot['end']} · #{allowed ? allowed.join('、') : '全部可接项目'}"
    end.join("；")
  end

  def initialize(data)
    @data = data
  end

  def on(day)
    @data.fetch("dates", {}).fetch(day.iso8601) { @data.dig("weekly", day.cwday.to_s) }
  end

  def conflict(start, finish, service_id)
    cursor = start
    # A long booking can span many repetitions of an identical week. After
    # seven complete regular days, only another exception can break coverage.
    regular_days = 0
    while cursor < finish
      day = cursor.to_date
      if regular_days == 7
        @exceptions ||= @data.fetch("dates", {}).keys.sort
        key = @exceptions.bsearch { |date| date >= day.iso8601 }
        return unless key

        cursor = self.class.date(key).in_time_zone
        return if cursor >= finish
        day = cursor.to_date
      end
      slots = on(day)
      return "未设置排班" if slots.nil?
      return "当天休息" if slots.empty?

      midnight = day.in_time_zone
      regular = cursor == midnight && !@data.fetch("dates", {}).key?(day.iso8601)
      regular_days = regular ? regular_days + 1 : 0
      limit = [ finish, midnight.tomorrow ].min
      slots.each do |slot|
        ends = midnight + seconds(slot.fetch("end"))
        next if ends <= cursor
        break if midnight + seconds(slot.fetch("start")) > cursor
        return "时段不含该项目" unless slot.fetch("service_ids", [ service_id ]).include?(service_id)

        cursor = [ ends, limit ].min
        break if cursor >= limit
      end
      return "排班无法连续覆盖全程" if cursor < limit
    end
    nil
  end

  def seconds(value)
    @seconds ||= {}
    @seconds[value] ||= value.first(2).to_i * 3600 + value.last(2).to_i * 60
  end

  def self.normalize(rows)
    raise Invalid, "请添加时段，或明确选择全天休息" if rows.empty?

    slots = rows.map do |row|
      start, stop = row.values_at("start", "end")
      unless TIME.match?(start.to_s) && (stop == "24:00" || TIME.match?(stop.to_s)) && start < stop
        raise Invalid, "请按 09:00 格式填写起止时间。结束须晚于开始，跨日请在 24:00 拆开。"
      end
      slot = { "start" => start, "end" => stop }
      if row["scope"] == "only"
        ids = Array(row["service_ids"]).map { |id| Directory.id(id) }.uniq
        raise Invalid, "仅指定项目时请至少选择一个有效项目" if ids.empty? || ids.include?(nil)
        slot["service_ids"] = ids.sort
      elsif row["scope"] != "all"
        raise Invalid, "请选择时段适用的项目范围"
      end
      slot
    end.sort_by { |slot| slot["start"] }
    if slots.each_cons(2).any? { |a, b| a["end"] > b["start"] }
      raise Invalid, "时段不能重叠，前一段结束时可以开始下一段"
    end
    slots
  end
end
