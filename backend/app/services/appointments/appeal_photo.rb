module Appointments
  class AppealPhoto < RestrictedImage
    def initialize(file, row)
      super(file, label: "申诉凭证", scope: self.class.scope(row, row.version))
    end

    def self.scope(row, version)
      [ "review appeal", row.id, row.worker_id, version ].join("/")
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("review appeal proof v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.read(row, id)
      raise Patients::Denied unless row.appeal.fetch("attachment_ids").include?(id)
      unpack(row.appeal_photos_attachments.find(id), scope(row, row.appeal.fetch("version")))
    end
  end
end
