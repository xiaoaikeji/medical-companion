module Directory
  # Unchanged values, a newly confirmed map point and an explicit clear are
  # different inputs. Never assign an invalid string to a decimal attribute.
  class CampusPosition
    UNCONFIRMED = "地图位置未确认。请重新选点，或明确清除选点。"
    INVALID = "经纬度须成对、在有效范围内，且最多 7 位小数。请重新选点。"
    NUMBER = /\A[+-]?\d{1,3}(?:\.\d{1,7})?\z/

    def self.apply(record, attributes)
      action = attributes[:position_action].presence || "keep"
      raw = attributes.values_at(:longitude, :latitude)
      values = [ decimal(raw[0], 180), decimal(raw[1], 90) ]
      case action
      when "keep"
        sent = attributes.key?(:longitude) || attributes.key?(:latitude)
        return invalid(record, UNCONFIRMED) if sent && values != [ record.longitude, record.latitude ]
      when "select"
        return invalid(record, INVALID) unless values.all? { |n| n.is_a?(BigDecimal) } && !values.all?(&:zero?)
        record.longitude, record.latitude = values
      when "clear"
        return invalid(record, UNCONFIRMED) unless raw.all?(&:blank?)
        record.longitude = record.latitude = nil
      else
        return invalid(record, UNCONFIRMED)
      end
      record.position_action = action
      nil
    end

    def self.decimal(value, limit)
      return nil if value.nil? || value == ""
      return :invalid unless NUMBER.match?(value.to_s)

      number = BigDecimal(value.to_s)
      number.abs <= limit ? number : :invalid
    end

    def self.invalid(record, message)
      record.position_action = "invalid"
      message
    end
    private_class_method :decimal, :invalid
  end
end
