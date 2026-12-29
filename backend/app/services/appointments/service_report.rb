module Appointments
  # An original-order work report has a different encrypted purpose from
  # medical feedback. An old attachment, or a client flag, cannot create one.
  class ServiceReport < FeedbackPhoto
    extend ContactFields
    STAMP = "buyer_service_report_v1"

    def self.scope(order) = "service-report/v1/#{order.user_id}/#{super}"

    def self.seal_text(order, text)
      # Follow the original order's document checks, including separated
      # and full-width copies. Do not put a mobile number in a work report.
      compact = normalized(text)
      raise Intake::Invalid if compact.match?(/\p{Nd}{17}[\p{Nd}x]|(?<!\d)1[3-9]\d{9}(?!\d)/)
      reject_document_copies!(order.patient, [ text ]) do |number|
        key = normalized(number)
        key.present? && compact.include?(key)
      end
      super
    rescue Intake::Invalid, ActiveRecord::Encryption::Errors::Base
      raise Catalog::Error, "请核实工作报告，勿填写证件或手机号"
    end

    def self.mark!(flow)
      raise Patients::Denied unless flow.instance_of?(Completion) && Order.current_transaction.open?
      order = flow.order
      order.fulfillment[STAMP] = cipher.encrypt_and_sign(evidence(order), purpose: "#{scope(order)}/submission")
    end

    # Check the recorded purpose, original customer and ordered attachments
    # without opening the report or downloading a photo during discovery.
    def self.current?(order)
      stamp = order.fulfillment[STAMP]
      stamp.is_a?(String) && stamp.present? &&
        cipher.decrypt_and_verify(stamp, purpose: "#{scope(order)}/submission") == evidence(order)
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, KeyError, TypeError, ArgumentError
      false
    end

    def self.for_buyer(flow, identity, position:)
      raise Patients::Denied unless flow.instance_of?(Completion) && identity.is_a?(UserApp) && Order.current_transaction.open?
      order = flow.order
      raise Patients::Denied unless order.user_id == identity.user_id &&
        FeedbackSubmission.check!(order).submitted && current?(order)

      ids = order.fulfillment.fetch("feedback_photo_ids")
      reference = { number: order.order_no, version: order.lock_version }
      if position.nil?
        text = read_text(order, ids).fetch(:feedback)
        raise Patients::Denied unless text || ids.any?
        result = reference.merge(feedback: text, photo_count: ids.length)
        audit_read!(flow, "service_report_read")
      else
        raise Patients::Denied unless position.is_a?(Integer) && position.between?(1, ids.size)
        type, bytes = read_image(order, ids.fetch(position - 1))
        result = reference.merge(position: position, content_type: type, base64: Base64.strict_encode64(bytes))
        audit_read!(flow, "service_report_photo_read")
      end
      result
    rescue FeedbackSubmission::Inconsistent, ActiveSupport::MessageEncryptor::InvalidMessage, MediaUpload::Invalid,
        ActiveStorage::Error, KeyError, ArgumentError, TypeError, ActiveRecord::RecordNotFound,
        ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid, IOError, SystemCallError
      raise Patients::Denied, cause: nil
    end

    def self.normalized(text)
      text.unicode_normalize(:nfkc).downcase.gsub(/[^\p{Alnum}]/, "")
    end

    def self.evidence(order)
      data = order.fulfillment
      blobs = order.feedback_photos_attachments.pluck(:id, :blob_id).to_h
      [ data.fetch("completion_submitted_at"), (Checkout.fingerprint(data["feedback"]) if data["feedback"]),
        data.fetch("feedback_photo_ids").map { |id| [ id, blobs.fetch(id) ] } ]
    end
    private_class_method :normalized, :evidence
  end
end
