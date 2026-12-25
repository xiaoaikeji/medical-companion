module Appointments
  # One service interval. A pending hold blocks time without changing purchased
  # minutes. A confirmed receipt awaiting review cannot extend the service.
  class OvertimeLedger
    attr_reader :rows

    def initialize(order, rows = nil)
      @order = order
      @rows = rows || Order.for_parents(order.id).order(:id).lock.to_a
    end

    def self.adjustment(row)
      entries = row.overtime_refunds.filter_map { |r| r.dig("applied", "commission") if r["status"] == "succeeded" }
      entries.max_by { |entry| entry.fetch("refunded_cents") } || {}
    end

    def self.estimated_commission(row)
      rate = row.checkout.dig("commission", "overtime_bps")
      return unless rate.is_a?(Integer) && rate.between?(0, 10000)
      Rational(row.item.fetch("price") * rate, 10000).round
    end

    def paid
      rows.select { |r| r.payment_status == "paid" && r.status.in?(%w[scheduled in_service pending_completion completed]) &&
        r.details["extension_state"] != "review" }
    end

    def minutes
      paid.sum do |row|
        value = row.details["extra_minutes"]
        raise Catalog::Error, "请核实加时分钟数" unless value.is_a?(Integer) && value.positive?
        value
      end
    end

    def base_end
      Time.zone.iso8601(@order.fulfillment.fetch("started_at")) + @order.item.fetch("duration").minutes
    end

    def expected_end = base_end + minutes.minutes
    def received
      rows.sum(&:paid) unless rows.any? { |row| row.reported_paid.nil? }
    end
    def pending = rows.find { |r| r.status == "pending_payment" }

    def reserved_until(base = base_end)
      ends = rows.filter_map do |row|
        next unless row.status != "cancelled" && row.payment_status.in?(%w[unpaid paying]) && (hold = row.details["extra_hold"])
        from, to = %w[start_at end_at].map { |key| Time.zone.iso8601(hold.fetch(key)) }
        raise Catalog::Error, "请核实加时占位" unless from < to
        to
      end
      [ base + minutes.minutes, *ends ].max
    end

    def clear!(except: nil)
      ambiguous = rows.excluding(except).any? do |row|
        row.status == "pending_payment" || row.payment_review? || row.details["extension_state"] == "review" ||
          row.details["partial"] || row.refund_status != "none"
      end
      raise Catalog::Error, "请先核对已有补款、履行或退款记录" if ambiguous
    end
  end
end
