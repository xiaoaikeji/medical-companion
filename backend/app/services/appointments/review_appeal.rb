module Appointments
  class ReviewAppeal
    # The received review is direction 1. Use direction 2 only to recheck
    # the actual worker and active identity, never to return internal text.
    def self.recipient(session, id)
      ReviewOrigin.with_session(session, id, 2) do |identity, actor|
        row = Review.lock.find_by!(order_id: identity.order.id, direction: 1, taker_id: identity.taker_id, worker_id: actor.id)
        row.association(:order).target = identity.order
        yield row, actor
      end
    end
    private_class_method :recipient

    def self.received(session, id)
      recipient(session, id) do |row, _|
        raise Patients::Denied unless row.public? || row.appeal
        data = { id: row.id, appeal: progress(row) }
        if row.public?
          data.merge!(version: row.version, rating: row.rating, content: row.read(row.content, "text"),
            photos: row.current["photos"].pluck("id"))
        end
        data
      end
    end

    def self.progress(row)
      a = row.appeal
      return unless a
      a.slice("no", "version", "status", "submitted_at", "accepted_at", "closed_at", "attachment_ids").merge(
        "reply" => row.read(a["reply"], "reply/#{a['no']}", a["decided_version"]))
    end
    private_class_method :progress

    def self.request!(session, id, review_id:, version:, reason:, photos: [])
      blobs = []
      prepare = lambda do |&work|
        recipient(session, id) do |row, actor|
          raise Patients::Denied unless row.id == review_id
          next progress(row) if row.appeal
          raise Catalog::Error, "收到的评价已更新，请核对当前版本" unless row.public? && row.version == version
          work.call(row, actor)
        end
      end
      uploads = prepare.call do |row, _|
        raise Catalog::Error, "请核对申诉凭证" unless photos.is_a?(Array)
        Change.note(reason)
        photos.map { |file| AppealPhoto.new(file, row) }
      end
      return uploads if uploads.is_a?(Hash)
      uploads.each { |upload| blobs << upload.create_blob! }
      attempts = 0
      begin
        prepare.call do |row, actor|
          at = Time.current.floor(6)
          no = BusinessNumber.generate(at)
          ids = Review.no_touching { blobs.map { |blob| row.appeal_photos_attachments.create!(blob: blob).id } }
          item = { "no" => no, "version" => row.version, "status" => "pending", "submitted_at" => at.iso8601(6),
            "applicant_id" => actor.id, "reason" => row.seal(Change.note(reason), "appeal/#{no}"), "attachment_ids" => ids }
          row.control["appeals"] = { no => item }
          row.order.save!
          Reviews.audit!(row, actor, "appealed", appeal_no: no)
          progress(row)
        end
      rescue ActiveRecord::RecordNotUnique => error
        attempts += 1
        raise unless error.message.include?("unique_review_appeal") && attempts < 5
        retry
      end
    ensure
      blobs.each { |blob| blob.purge unless blob.attachments.exists? }
    end

    def self.photo(session, id, no:, attachment_id:)
      recipient(session, id) do |row, _|
        raise Patients::Denied unless row.appeal && row.appeal["no"] == no
        AppealPhoto.read(row, attachment_id)
      end
    end

    def self.staff_photo(admin, id, review_id:, no:, attachment_id:, kind:)
      ReviewOrigin.with_staff(admin, id, review_id) do |row, actor|
        a = row.appeal
        raise Patients::Denied unless a && a["no"] == no
        data = case kind
        when "proof" then AppealPhoto.read(row, attachment_id)
        when "original" then ReviewPhoto.read(row, row.appealed_version, attachment_id)
        else raise Patients::Denied
        end
        Reviews.audit!(row, actor, "evidence", appeal_no: no, checked_version: a["version"])
        data
      end
    end
  end
end
