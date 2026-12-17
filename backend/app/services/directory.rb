module Directory
  def self.id(raw)
    n = raw.to_s
    n.to_i if /\A[1-9]\d{0,18}\z/.match?(n) && n.to_i < 2**63
  end

  def self.booking
    Setting.find_by(key: "booking") || Setting.new(key: "booking", settings: {})
  end
end
