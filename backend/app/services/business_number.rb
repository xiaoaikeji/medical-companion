# For ordinary business records only. Payment/refund numbers and external
# identifiers have their own formats. Each table enforces its own uniqueness.
module BusinessNumber
  FORMAT = /\A[0-9]{12}\z/

  def self.generate(created_at = Time.current)
    created_at.in_time_zone("Asia/Shanghai").strftime("%y%m%d") + format("%06d", SecureRandom.random_number(1_000_000))
  end
end
