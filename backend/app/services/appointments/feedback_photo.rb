module Appointments
  class FeedbackPhoto < RestrictedImage
    def initialize(file, order)
      super(file, label: "服务反馈图片", scope: self.class.scope(order))
    end

    def self.scope(order)
      "feedback/#{order.id}/#{order.patient_id}/#{order.fulfillment.fetch('attempt_no')}/#{order.details.fetch('arrangement_revision', 0)}"
    end

    def self.seal_text(order, text)
      cipher.encrypt_and_sign(text, purpose: "#{scope(order)}/text")
    end

    # No patient-issued medical feedback grants are connected yet. A verified
    # payer, even one who created the patient profile, is insufficient.
    def self.authorized?(identity, order) = false

    # Only Completion constructs the flow, under the buyer's session and
    # order locks. A raw order and attachment pair is never an access grant.
    def self.read(flow, identity, photo: nil)
      raise Patients::Denied unless flow.instance_of?(Completion) && identity.is_a?(UserApp) && Order.current_transaction.open?
      order = flow.order
      raise Patients::Denied unless identity.user_id == order.user_id &&
        FeedbackSubmission.check!(order).submitted
      ids = order.fulfillment.fetch("feedback_photo_ids")
      raise Patients::Denied unless photo.nil? || (photo.is_a?(Integer) && ids.include?(photo))
      raise Patients::Denied unless authorized?(identity, order).equal?(true)

      result = photo.nil? ? read_text(order, ids) : read_image(order, photo)
      audit_read!(flow, "feedback_read")
      result
    rescue FeedbackSubmission::Inconsistent, ActiveSupport::MessageEncryptor::InvalidMessage, MediaUpload::Invalid,
        ActiveStorage::Error, KeyError, ArgumentError, TypeError, ActiveRecord::RecordNotFound,
        ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid, IOError, SystemCallError
      raise Patients::Denied, cause: nil
    end

    def self.audit_read!(flow, event)
      order = flow.order
      log = flow.audit!(event)
      raise Patients::Denied unless log.is_a?(Log) && log.persisted? && log.status == "success" && log.source == "user" &&
        log.action == "appointment.#{event}" && log.actor_type == "User" && log.actor_id == order.user_id &&
        log.target_type == "Order" && log.target_id == order.id
    end

    def self.read_text(order, ids)
      encrypted = order.fulfillment["feedback"]
      if encrypted
        body = cipher.decrypt_and_verify(encrypted, purpose: "#{scope(order)}/text")
        raise Patients::Denied unless body.is_a?(String) && body.match?(/[^\p{Space}\p{Cf}\p{Cc}]/)
      end
      { feedback: body, photos: ids.dup }
    end

    def self.read_image(order, id)
      type, bytes = unpack(order.feedback_photos_attachments.find(id), scope(order))
      raise Patients::Denied unless bytes.is_a?(String) && bytes.bytesize.between?(1, PURPOSES.fetch(:content_image).fetch(:limit)) &&
        Marcel::MimeType.for(StringIO.new(bytes)) == type
      [ type, bytes ]
    end

    def self.cipher
      key = Rails.application.key_generator.generate_key("appointment feedback v1", 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: :json)
    end
    private_class_method :audit_read!, :cipher, :unpack, :read_text, :read_image
  end
end
