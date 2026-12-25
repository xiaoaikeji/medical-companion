module Appointments
  class Compensation
    STATES = { "pending" => "待核实", "approved" => "已核准到账", "rejected" => "已驳回" }.freeze
    ACTIONS = { "appointment.compensation_requested" => "申请出发与到场补偿",
      "appointment.compensation_viewed" => "查看补偿凭证", "appointment.compensation_downloaded" => "下载补偿凭证",
      "appointment.compensation_approved" => "核准补偿并到账", "appointment.compensation_rejected" => "驳回补偿",
      "appointment.compensation_refund" => "核实未履约全退" }.freeze
    EVENTS = ACTIONS.slice("appointment.compensation_requested", "appointment.compensation_approved", "appointment.compensation_rejected").freeze

    def self.request!(session, id, attempt:, departed_at:, journey:, reason:, photos:)
      blobs = []
      prepared = owner(session, id, attempt) do |row, actor, identity|
        next progress(row) if row.compensation
        check_applicant!(row, actor, identity)
        raise Catalog::Error, "请填写实际出发时间" unless departed_at.is_a?(Time)
        CompensationCase.new(row).verify!(departed_at)
        raise Catalog::Error, "请上传行程凭证" unless photos.is_a?(Array) && photos.any?
        photos.map { |file| CompensationPhoto.new(file, row) }
      end
      return prepared if prepared.is_a?(Hash)

      route, note = Change.note(journey), Change.note(reason)
      prepared.each { |upload| blobs << upload.create_blob! }
      owner(session, id, attempt) do |row, actor, identity|
        next progress(row) if row.compensation
        check_applicant!(row, actor, identity)
        CompensationCase.new(row).verify!(departed_at)
        reference = Setting.lock("FOR SHARE").find_by(key: "withdrawal")&.settings&.dig("compensation_cents")
        ids = blobs.map { |blob| row.compensation_photos_attachments.create!(blob: blob).id }
        claim = { "user_id" => actor.id, "attempt_no" => attempt, "taker_id" => row.cancellation.fetch("taker_id"),
          "requested_at" => Time.current.iso8601(6), "departed_at" => departed_at.iso8601(6), "status" => "pending",
          "attachment_ids" => ids, "reference_cents" => (reference if reference.is_a?(Integer) && reference >= 0) }
        claim["journey"] = seal(row, claim, "journey", route)
        claim["application_reason"] = seal(row, claim, "application_reason", note)
        (row.details["fulfillment"] ||= {})["compensations"] = { actor.id.to_s => claim }
        refund = row.cancellation_request
        reroute = refund && refund["status"] == "requested" && !refund["attempted"] && refund["decision"] == "auto_service"
        refund.merge!("decision" => "manual", "review_reason" => "exception") if reroute
        row.save!
        Cancellation.audit!(row, nil, "manual_refund") if reroute
        audit!(row, actor, "requested")
        progress(row)
      end
    ensure
      blobs.each { |blob| blob.purge unless blob.attachments.exists? }
    end

    def self.read(session, id, attempt:)
      owner(session, id, attempt) { |row| progress(row) }
    end

    def self.photo(session, id, attempt:, attachment_id:, download: false)
      owner(session, id, attempt) { |row, actor| evidence(row, actor, attachment_id, download) }
    end

    def self.staff_photo(admin, id, attachment_id:, download: false)
      Admins::UserAccess.with_order_handler(admin) do |scope, actor|
        row = scope.appointments.lock("FOR SHARE").find(Directory.id(id))
        CompensationCase.new(row).verify!
        evidence(row, actor, attachment_id, download)
      end
    end

    def self.evidence(row, actor, attachment_id, download)
      raise Patients::Denied unless row.compensation
      content = CompensationPhoto.read(row, Directory.id(attachment_id))
      audit!(row, actor, download ? "downloaded" : "viewed")
      content
    end

    def self.owner(session, id, attempt)
      raise Patients::Denied unless session.is_a?(Patients::Session)
      session.transaction do |actor, identity|
        row = Order.appointments.where(status: "cancelled").lock.find(Directory.id(id))
        raise Patients::Denied unless row.cancellation["taker_user_id"] == actor.id && row.cancellation["attempt_no"] == attempt
        CompensationCase.new(row).verify!
        yield row, actor, identity
      end
    end

    def self.check_applicant!(row, actor, identity)
      person = Taker.live.lock("FOR SHARE").find_by!(id: row.cancellation["taker_id"], user_id: actor.id, status: [ 1, 4 ])
      raise Patients::Denied unless InvitationAccess.verified?(identity, person)
      raise Catalog::Error, "请核实历史补偿记录" if row.details.slice("compensations", "compensation").compact_blank.any? ||
        row.fulfillment["compensations"].present? || Fund.exists?(order_id: row.id, kind: Fund::COMPENSATION)
    end

    def self.progress(row)
      claim = row.compensation
      raise Patients::Denied unless claim
      data = claim.slice("status", "requested_at", "departed_at", "attachment_ids", "amount_cents", "reviewed_at")
      data.merge("order_no" => row.order_no, "journey" => text(row, "journey"),
        "application_reason" => text(row, "application_reason"), "reason" => text(row, "reason")).compact
    end

    def self.purpose(row, claim, field)
      terms = claim.values_at("departed_at", "requested_at", "attachment_ids", "reference_cents")
      terms += claim.values_at("status", "amount_cents", "reviewer_id", "reviewed_at") if field == "reason"
      [ CompensationPhoto.scope(row), field, *terms ].to_json
    end

    def self.seal(row, claim, field, value)
      RefundReview.note_cipher.encrypt_and_sign(value, purpose: purpose(row, claim, field))
    end

    def self.text(row, field)
      claim = row.compensation
      return unless claim[field]
      RefundReview.note_cipher.decrypt_and_verify(claim[field], purpose: purpose(row, claim, field))
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, TypeError
      nil
    end

    def self.audit!(row, actor, action)
      claim = row.compensation
      event = Log.record!(category: "appointment", source: actor.is_a?(Admin) ? "admin" : "user", actor: actor, target: row,
        action: "appointment.compensation_#{action}", details: claim.slice("attempt_no", "taker_id", "fund_id", "amount_cents")
          .merge("order_no" => row.order_no))
      InvitationNotice.enqueue(event) if EVENTS.key?(event.action)
    end

    private_class_method :owner, :progress, :purpose, :evidence, :check_applicant!
  end
end
