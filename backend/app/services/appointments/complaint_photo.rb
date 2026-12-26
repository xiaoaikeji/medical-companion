module Appointments
  class ComplaintPhoto < RestrictedImage
    def initialize(file, order, key)
      super(file, label: "投诉图片", scope: self.class.scope(order, key))
    end

    def self.scope(order, key)
      [ "complaint", order.id, order.user_id, key ].join("/")
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("appointment complaint photo v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.read(order, item, id)
      raise Patients::Denied unless item.fetch("attachment_ids").include?(id)
      unpack(order.complaint_photos_attachments.find(id), scope(order, item.fetch("key")))
    end
  end
end
