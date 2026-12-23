# Convert integer cents exactly once. Fields with a separate unit need the
# numeric string. Callers distinguish unknown amounts from a known zero.
module Yuan
  def self.format(cents, unit: true)
    return if cents.nil?

    value = ActiveSupport::NumberHelper.number_to_rounded(cents.to_d / 100, precision: 2,
      strip_insignificant_zeros: true, separator: ".", delimiter: "")
    unit ? "#{value} 元" : value
  end
end
