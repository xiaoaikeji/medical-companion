# Internal, server-supplied facts only. No application filter: one person has
# one calendar. Callers must include adjacent bookings outside the requested day.
class TakerCommitments
  ACTIVE = %i[held payment_unknown invited accepted serving extended].freeze
  RELEASED = %i[closed cancelled completed released].freeze
  Window = Data.define(:start, :finish, :campus, :state)

  def initialize(taker, settings:, campus:, orders:, exclude_order_id: nil, patient_id: nil, presence: false)
    @campus = campus
    @travel = Directory::TRAVEL.keys.index_with { |key| Directory.travel(settings, key).minutes }
    @leaves = taker.schedule.fetch("leaves", []).filter_map do |leave|
      next unless leave["status"].in?(%w[pending approved])

      start, finish = %w[start_at end_at].map { |key| Time.zone.iso8601(leave.fetch(key)) }
      raise Catalog::Error, "请核对请假起止时间" unless finish > start
      start...finish
    end
    destinations, orders = orders.partition { |o| o.is_a?(Hash) && o[:state] == :ended }
    active = orders.reject do |order|
      raise Catalog::Error, "请核对预约状态" unless order.is_a?(Hash) && order[:order_id].present? &&
        (ACTIVE.include?(order[:state]) || RELEASED.include?(order[:state]) || order[:state] == :coordinating)
      RELEASED.include?(order[:state]) || (exclude_order_id && order[:order_id] == exclude_order_id)
    end
    active.each do |o|
      next if o[:state] == :coordinating && !o[:start_at]
      unless o[:start_at].is_a?(Time) && o[:end_at].is_a?(Time) && o[:start_at] < o[:end_at] &&
          o.values_at(:actual_start_at, :actual_end_at, :extended_until).compact.all? { |t| t.is_a?(Time) }
        raise Catalog::Error, "请核对预约起止时间"
      end
    end
    @patients = active.select do |o|
      presence && patient_id && patient_id == o[:patient_id] && o[:requires_presence] && o[:start_at]
    end
    busy = active.select { |o| o[:taker_id] == taker.id && ACTIVE.include?(o[:state]) }
    @windows = busy.group_by { |o| o.fetch(:order_id) }.values.map do |parts|
      # Extension rows carry the parent order ID. Never charge travel between them.
      locations = parts.map { |o| Directory.id(o[:confirmed_hospital_id]) }.uniq
      Window.new(parts.map { |o| self.class.start_of(o) }.min, parts.map { |o| self.class.finish_of(o) }.max,
        locations.size == 1 ? locations.first : nil, parts.first[:state])
    end
    destinations.each do |o|
      next if o[:taker_id] != taker.id || o[:order_id] == exclude_order_id
      finish = o.fetch(:actual_end_at)
      raise Catalog::Error, "请核实实际结束时间" unless finish.is_a?(Time)
      @windows << Window.new(finish, finish, Directory.id(o[:confirmed_hospital_id]), :ended)
    end
  rescue ArgumentError, KeyError
    raise Catalog::Error, "请核对请假或预约时间"
  end

  def conflict(start, finish)
    return "该时段请假" if @leaves.any? { |span| start < span.end && finish > span.begin }
    if @patients.any? { |o| start < self.class.finish_of(o) && finish > self.class.start_of(o) }
      return "服务对象须同时到场"
    end

    if (busy = @windows.find { |w| start < w.finish && finish > w.start })
      return "该时段已临时保留" if busy.state.in?(%i[held payment_unknown])
      return "该时段有待接邀请" if busy.state == :invited
      return "该时段已有服务安排"
    end
    previous = @windows.select { |w| w.finish <= start }.max_by(&:finish)
    following = @windows.select { |w| w.start >= finish }.min_by(&:start)
    return "距上一单赶路时间不足" if previous && previous.finish + gap(previous) > start
    "距下一单赶路时间不足" if following && finish + gap(following) > following.start
  end

  private

  def gap(window)
    @travel.fetch(@campus && window.campus == @campus ? "same_site_minutes" : "other_site_minutes")
  end

  def self.start_of(order)
    [ order.fetch(:start_at), order[:actual_start_at] ].compact.min
  end

  def self.finish_of(order)
    [ order.fetch(:end_at), order[:extended_until], order[:actual_end_at] ].compact.max
  end
end
