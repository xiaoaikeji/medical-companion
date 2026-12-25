module Appointments
  class CompensationPhoto < RestrictedImage
    def initialize(file, row)
      super(file, label: "行程凭证", scope: self.class.scope(row))
    end

    def self.scope(row)
      [ "compensation", row.id, *row.cancellation.values_at("attempt_no", "taker_id", "taker_user_id") ].join("/")
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("appointment compensation photo v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.read(row, id)
      raise Patients::Denied unless row.compensation.fetch("attachment_ids").include?(id)
      unpack(row.compensation_photos_attachments.find(id), scope(row))
    end
  end
end
