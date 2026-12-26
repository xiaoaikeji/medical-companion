module Appointments
  class ReviewPhoto < RestrictedImage
    def initialize(file, order, direction, key)
      super(file, label: "评价图片", scope: self.class.scope(order.id, direction, key))
    end

    def self.scope(order_id, direction, key)
      [ "review", order_id, direction, key ].join("/")
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("appointment reviews v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.read(row, item, id)
      source = item.fetch("photos").find { |photo| photo["id"] == id }
      raise Patients::Denied unless source
      unpack(row.photos_attachments.find(id), scope(row.order_id, row.direction, source.fetch("key")))
    end
  end
end
