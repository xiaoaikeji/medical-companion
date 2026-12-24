module Appointments
  class ArrivalPhoto < RestrictedImage
    def initialize(file, order)
      super(file, label: "签到现场照片", scope: self.class.scope(order))
    end

    def self.scope(order)
      "arrival/#{order.id}/#{order.assignment.fetch('attempt_no')}/#{order.details.fetch('arrangement_revision', 0)}"
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("appointment arrival photo v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.read(order)
      id = order.fulfillment.fetch("photo_id")
      unpack(order.arrival_photos_attachments.find(id), scope(order))
    end
  end
end
