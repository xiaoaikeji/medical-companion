module Admins::AvailabilitiesHelper
  # Both ends of each range are eligible start minutes.
  def start_periods(ranges)
    { "凌晨" => 0..359, "上午" => 360..719, "下午" => 720..1079, "晚间" => 1080..1439 }.filter_map do |label, period|
      times = ranges.filter_map do |first, last|
        next if last < period.begin || first > period.end

        [ first.clamp(period), last.clamp(period) ].uniq.map { |m| format("%02d:%02d", m / 60, m % 60) }.join(" – ")
      end
      [ label, times ] if times.any?
    end
  end
end
