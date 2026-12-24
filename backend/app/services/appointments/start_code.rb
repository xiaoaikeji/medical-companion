module Appointments
  # All reads and attempts run under the original order lock. Only the
  # authenticated buyer receives plaintext. Removing the envelope ends use.
  class StartCode
    def initialize(order, data)
      @order, @data = order, data
    end

    def issue!
      used = @order.details.fetch("arrival_history", []).pluck("code_tag")
      key = Rails.application.key_generator.generate_key("appointment retired code v1", 32)
      loop do
        value = format("%06d", SecureRandom.random_number(1_000_000))
        tag = OpenSSL::HMAC.hexdigest("SHA256", key, "#{@order.id}/#{value}")
        next if used.include?(tag)
        @data["code_tag"] = tag
        @data["verification"] = { "sealed" => cipher.encrypt_and_sign(value, purpose: purpose) }
        break
      end
    end

    def read
      value = cipher.decrypt_and_verify(record.fetch("sealed"), purpose: purpose)
      raise Patients::Denied unless value.is_a?(String) && value.match?(/\A\d{6}\z/)
      value
    rescue KeyError, ActiveSupport::MessageEncryptor::InvalidMessage
      raise Patients::Denied
    end

    # Wrong answers are committed results, never exceptions from this transaction.
    def check(input)
      now = Time.current
      if record["until"]
        return :paused if now < Time.zone.iso8601(record["until"])
        record.except!("until", "failures", "attempt_versions")
      end
      if input.is_a?(String) && input.bytesize == 6 && ActiveSupport::SecurityUtils.secure_compare(read, input)
        record.except!("failures", "attempt_versions")
        return :valid
      end

      record["failures"] = record.fetch("failures", 0) + 1
      if record["failures"] >= 5
        record["until"] = (now + 10.minutes).iso8601(6)
        :locked
      else
        :incorrect
      end
    end

    private

    def record = @data.fetch("verification")
    def purpose = [ @order.id, @data.fetch("scope"), @data.fetch("checked_in_at") ].to_json

    def cipher
      key = Rails.application.key_generator.generate_key("appointment start code v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end
  end
end
