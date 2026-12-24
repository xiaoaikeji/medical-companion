module Appointments
  class FeedbackPhoto < RestrictedImage
    def initialize(file, order)
      super(file, label: "服务反馈图片", scope: self.class.scope(order))
    end

    def self.scope(order)
      "feedback/#{order.id}/#{order.patient_id}/#{order.fulfillment.fetch('attempt_no')}/#{order.details.fetch('arrangement_revision', 0)}"
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("appointment feedback v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end

    def self.read(order, id)
      raise Patients::Denied unless order.fulfillment.fetch("feedback_photo_ids").include?(id)
      unpack(order.feedback_photos_attachments.find(id), scope(order))
    end

    # No patient-issued medical feedback grants are connected yet. A verified
    # payer, even one who created the patient profile, is insufficient.
    def self.authorized?(identity, order) = false
  end
end
