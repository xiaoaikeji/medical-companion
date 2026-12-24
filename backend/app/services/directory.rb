module Directory
  def self.id(raw)
    n = raw.to_s
    n.to_i if /\A[1-9]\d{0,18}\z/.match?(n) && n.to_i < 2**63
  end

  def self.payment_minutes(record = booking)
    value = record.settings.fetch("payment_minutes", 15)
    return value if value.is_a?(Integer) && value.between?(1, 2**31 - 1)

    raise Catalog::Error, "请核对预约设置中的付款时限"
  end

  def self.accept_minutes(record = booking)
    value = record.settings.fetch("accept_minutes", 15)
    return value if value.is_a?(Integer) && value.between?(1, 2**31 - 1)

    raise Catalog::Error, "请核对预约设置中的接单时限"
  end

  PATIENT_LIMIT = 10

  def self.patient_limit(record = booking)
    record.settings.fetch("patient_limit", PATIENT_LIMIT)
  end

  TRAVEL = { "same_site_minutes" => 10, "other_site_minutes" => 30 }.freeze

  def self.travel(settings, key)
    value = settings.fetch(key, TRAVEL.fetch(key))
    raise Catalog::Error, "请核对预约设置中的赶路间隔" unless value.is_a?(Integer) && value >= 0

    value
  end

  def self.booking
    Setting.find_by(key: "booking") || Setting.new(key: "booking", settings: {})
  end
end
